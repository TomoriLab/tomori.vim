assert(require('tomori.settings').get().number == false, 'the setting was lost on restart')
assert(not vim.wo.number, 'the setting was not applied on restart')
