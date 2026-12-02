-- CueSmith LSP configuration for Neovim 0.10+ and 0.11+
-- Uses vim.lsp.config / vim.lsp.enable on Neovim 0.11+, with a vim.lsp.start
-- FileType autocmd fallback for Neovim 0.10.

vim.filetype.add({
  extension = {
    cue = "cue",
  },
})

local cmd = { vim.env.CUESMITH_BIN or "cuesmith", "lsp" }
local root_markers = { "cue.mod", ".git" }

if vim.lsp and vim.lsp.config and vim.lsp.enable then
  vim.lsp.config("cuesmith", {
    cmd = cmd,
    filetypes = { "cue" },
    root_markers = root_markers,
  })
  vim.lsp.enable("cuesmith")
else
  vim.api.nvim_create_autocmd("FileType", {
    pattern = "cue",
    callback = function(args)
      local root_dir = vim.fs.root(args.buf, root_markers)
        or vim.fs.dirname(vim.api.nvim_buf_get_name(args.buf))
      vim.lsp.start({
        name = "cuesmith",
        cmd = cmd,
        root_dir = root_dir,
      })
    end,
  })
end
