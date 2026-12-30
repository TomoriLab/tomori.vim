-- The catalog is metadata, not permission to send text. Hold callbacks so the
-- controls see refreshes, cancellation and account changes in different orders.
local api = vim.api
local requests, checks, applied = {}, 0, {}
package.loaded['tomori.completion.worker'] = {
  models = function(callback)
    local request = { finish = callback }
    requests[#requests + 1] = request
    return function() request.cancelled = true end
  end,
}
package.loaded['tomori.security'] = {
  check = function(_, done)
    checks = checks + 1
    done(true)
  end,
}
local session = require('tomori.completion.session')
require('tomori.completion.controller').configure = function(root, draft)
  applied[#applied + 1] = vim.deepcopy(draft)
  return session.set(root, draft)
end
vim.cmd.edit('main.lua')
local origin = api.nvim_get_current_win()
local root = assert(session.root(0))
local catalog = {
  { provider = 'openai-codex', model = 'editor-default', default = true },
  { provider = 'second', model = 'editor-fast', default = false },
  { provider = 'third', model = 'editor-fast', default = false },
}
local function input(keys)
  api.nvim_feedkeys(vim.keycode(keys), 'xt', false)
end
local function has(text)
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find(text, 1, true) ~= nil
end
local function finish(index, models, reason)
  requests[index].finish(models, reason)
  local done = false
  vim.schedule(function() done = true end)
  assert(vim.wait(1000, function() return done end))
end

vim.cmd.TomoriCompletion()
assert(has('choco-pi') and has('Loading models') and checks == 0)
input('jjl')
assert(has('Suggestions  off') and #applied == 0)
finish(1, {})
assert(has('/login') and checks == 0)
input('lr')
assert(has('Suggestions  off') and has('Loading models'))
input('r')
assert(requests[2].cancelled)
finish(3, nil, 'Account unavailable')
assert(has('Account unavailable'))
finish(2, catalog)
assert(not has('editor-default') and has('Account unavailable'))
input('r')
finish(4, catalog)
assert(has('editor-default') and has('openai-codex') and checks == 0)
input('lkk<CR>')
assert(vim.bo.filetype == 'tomori-completion-models' and has('(default)'))
input('<CR>')
assert(has('Suggestions  manual'), 'choosing the same model should retain the draft mode')
input('j<CR>')
local query = 'not-found'
vim.ui.input = function(opts, cb)
  assert(opts.prompt == 'Filter models: ')
  cb(query)
end
input('/<CR>')
assert(has('No matches') and vim.bo.filetype == 'tomori-completion-models')
query = 'FAST'
input('/')
assert(has('second') and has('third') and not has('editor-default'))
input('<Down><CR>')
assert(has('third') and has('editor-fast') and has('Suggestions  off'))
input('jll')
assert(has('Suggestions  auto') and #applied == 0 and not session.get(root))
input('s')
assert(api.nvim_get_current_win() == origin and #applied == 1)
assert(vim.deep_equal(applied[1], {
  auth = 'choco-pi', provider = 'third', model = 'editor-fast', mode = 'auto',
}))

vim.cmd.TomoriCompletion()
input('s')
assert(#applied == 1, 'a saved active choice must be checked before applying again')
finish(5, catalog)
assert(has('third') and has('Suggestions  auto'))
input('r')
finish(6, { catalog[1] })
assert(has('third') and has('Model unavailable') and not has('editor-default'))
input('jjl')
assert(has('Suggestions  off') and checks == 0)
input('k<CR><CR>jl')
assert(has('editor-default') and has('Suggestions  manual'))
input('rkkk<CR>')
assert(requests[7].cancelled and checks == 1 and has('API key') and has('Suggestions  off'))
finish(7, catalog)
assert(has('API key') and not has('editor-default'))
input('<CR>')
assert(has('Loading models') and has('Suggestions  off'))
input('q')
assert(requests[8].cancelled and #applied == 1 and session.get(root).mode == 'auto')
vim.cmd.TomoriCompletion()
finish(8, { catalog[1] })
assert(has('Loading models') and has('third'))
vim.cmd.quit()
assert(requests[9].cancelled and api.nvim_get_current_win() == origin and checks == 1)
assert(vim.v.errmsg == '', vim.v.errmsg)
