// Standalone Node worker. Only the SDK sees the account; no agent session,
// project settings, extensions, or tools are loaded for inline completion.
import { access, readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { isAbsolute, join } from "node:path";
import { pathToFileURL } from "node:url";
import { type CompletionRequest, failureCode, streamCompletion } from "./pi.ts";

const [, , dist, agent] = process.argv;
const authPath = join(agent, "auth.json");
const options = {
  modelsPath: join(agent, "models.json"),
  modelsStorePath: join(homedir(), "models-store.json"), // isolated worker HOME
  allowModelNetwork: false,
  refreshOnCreate: false,
};
const providerId = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$/;
const modelId = /^[A-Za-z0-9][A-Za-z0-9._:/+-]{0,199}$/;
type Request =
  { type: "models"; id: number } | ({ type: "complete" } & CompletionRequest);
type Choice = { provider: string; model: string; default: boolean };

async function preference() {
  try {
    const path = join(agent, "settings.json");
    const json = await readFile(path, "utf8");
    const { defaultProvider, defaultModel } = JSON.parse(
      json.replace(/^\uFEFF/, ""),
    );
    return { defaultProvider, defaultModel };
  } catch {
    return {};
  }
}

async function run(request: Request, signal: AbortSignal) {
  const load = (file: string) => import(pathToFileURL(join(dist, file)).href);
  const { ReadOnlyAuthStorage } = await load("core/auth-storage.js");
  const credentials = new ReadOnlyAuthStorage(authPath);
  const accounts = await credentials.list({ signal });
  const providers = new Set<string>();
  for (const { providerId: id } of accounts) {
    if (providerId.test(id)) providers.add(id);
  }
  if (request.type === "complete" && !providers.has(request.provider)) {
    return { error: "login" };
  }
  if (!providers.size) return { models: [] };

  // Check only logged-in providers, using a store that cannot execute key
  // commands, refresh OAuth, or create files. Do not refresh remote catalogs.
  const { ModelRuntime, ModelRegistry } = await load("index.js");
  const catalog = await ModelRuntime.create({
    ...options,
    credentials,
    signal,
  });
  try {
    if (request.type === "models") {
      const models: Choice[] = [];
      const { defaultProvider, defaultModel } = await preference();
      for (const provider of providers) {
        for (const model of await catalog.getAvailable(provider, { signal })) {
          if (model.provider !== provider || !modelId.test(model.id)) continue;
          models.push({
            provider,
            model: model.id,
            default: provider === defaultProvider && model.id === defaultModel,
          });
          if (models.length > 4096) return { error: "limit" };
        }
      }
      models.sort((a, b) => Number(b.default) - Number(a.default));
      return { models };
    }
    const available = await catalog.getAvailable(request.provider, { signal });
    if (
      !available.some(
        ({ provider, id }: { provider: string; id: string }) =>
          provider === request.provider && id === request.model,
      )
    ) {
      return { error: "model" };
    }
  } finally {
    await catalog.dispose();
  }

  // Only a validated completion may let the SDK resolve the selected
  // credential and persist a rotated OAuth token in the existing profile.
  await access(authPath);
  signal.throwIfAborted();
  const runtime = await ModelRuntime.create({ ...options, authPath, signal });
  try {
    const loggedIn = await runtime.listCredentials({ signal });
    if (
      !loggedIn.some(
        ({ providerId }: { providerId: string }) =>
          providerId === request.provider,
      )
    ) {
      return { error: "login" };
    }
    const registry = new ModelRegistry(runtime);
    const model = registry.find(request.provider, request.model);
    if (!model) return { error: "model" };
    return await streamCompletion(request, registry, model, signal);
  } catch (error) {
    const reason = error instanceof Error ? error.message : undefined;
    return { error: failureCode(reason) };
  } finally {
    await runtime.dispose();
  }
}

let active: { id: number; controller: AbortController } | undefined;
let pending = Promise.resolve();

function receive(request: Request | { type: "cancel"; id: number }) {
  const { type, id } = request;
  if (!Number.isSafeInteger(id)) throw new Error();
  if (type === "cancel") {
    if (active?.id === id) active.controller.abort();
    return;
  }
  if (
    type !== "models" &&
    (type !== "complete" ||
      typeof request.provider !== "string" ||
      !providerId.test(request.provider) ||
      typeof request.model !== "string" ||
      !modelId.test(request.model) ||
      typeof request.prefix !== "string" ||
      typeof request.suffix !== "string" ||
      typeof request.filetype !== "string")
  ) {
    throw new Error();
  }

  // Supersession does not wait for a cancellation acknowledgement. Serialize
  // disposal and the next request so credential writes cannot race.
  active?.controller.abort();
  const controller = new AbortController();
  active = { id, controller };
  pending = pending.then(async () => {
    const { signal } = controller;
    const result = signal.aborted
      ? {}
      : await run(request, signal).catch(() => ({ error: "unavailable" }));
    if (active?.controller === controller) active = undefined;
    const reply = signal.aborted ? { error: "cancelled" } : result;
    let line = JSON.stringify({ id, ...reply });
    if (Buffer.byteLength(line) >= 2 ** 21) {
      line = JSON.stringify({ id, error: "limit" });
    }
    process.stdout.write(line + "\n");
  });
}

function stop() {
  active?.controller.abort();
  process.stdin.destroy();
}

process.once("SIGTERM", stop);
process.stdout.on("error", stop);
try {
  if (!isAbsolute(dist) || !isAbsolute(agent)) throw new Error();
  let line = Buffer.alloc(0);
  for await (const chunk of process.stdin) {
    line = Buffer.concat([line, chunk]);
    let end;
    while ((end = line.indexOf(10)) !== -1) {
      if (end > 128 * 1024) throw new Error();
      receive(JSON.parse(line.toString("utf8", 0, end)));
      line = line.subarray(end + 1);
    }
    if (line.length > 128 * 1024) throw new Error();
  }
} catch {
  process.exitCode = 1;
} finally {
  stop();
  await pending;
}
