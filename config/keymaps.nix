{
  globals = {
    "mapleader" = " ";
  };
  keymaps = [
    {
      action = "<esc>";
      key = "jk";
      mode = "i";
    }
    {
      action = "vim.lsp.buf.formatting()";
      key = "<leader>cf";
      mode = "n";
    }
    {
      action = "<cmd>Neogit<cr>";
      key = "<leader>g";
      mode = "n";
    }
    {
      action = "<cmd>LazyGit<cr>";
      key = "<leader>lg";
      mode = "n";
    }
    {
      action = "<C-\\><C-n>";
      key = "nm";
      mode = "t";
    }
  ];
}
