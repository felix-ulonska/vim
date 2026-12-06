{ ... }:
{
  # Main file tree (replaces CHADtree). Besides the usual git/diagnostics columns it
  # has a "pr" column (octo.lua): files changed in the current PR and open review
  # comment counts. It stays empty until PR mode is entered (<leader>pi / <leader>pe).
  plugins.neo-tree = {
    enable = true;
    settings = {
      close_if_last_window = true;
      filesystem = {
        hijack_netrw_behavior = "open_default"; # `nvim <dir>` / `:e <dir>` open neo-tree
        follow_current_file.enabled = true; # tree follows you while jumping around
        use_libuv_file_watcher = true;
        components.pr.__raw = "function(...) return Pr and Pr.neotree_component(...) or {} end";
        # neo-tree defaults (3.41) + { "pr" }
        renderers.__raw = ''
          {
            directory = {
              { "indent" },
              { "icon" },
              { "current_filter" },
              {
                "container",
                content = {
                  { "name", zindex = 10 },
                  { "symlink_target", zindex = 10, highlight = "NeoTreeSymbolicLinkTarget" },
                  { "clipboard", zindex = 10 },
                  { "pr", zindex = 20, align = "right" },
                  { "diagnostics", errors_only = true, zindex = 20, align = "right", hide_when_expanded = true },
                  { "git_status", zindex = 10, align = "right", hide_when_expanded = true },
                },
              },
            },
            file = {
              { "indent" },
              { "icon" },
              {
                "container",
                content = {
                  { "name", zindex = 10 },
                  { "symlink_target", zindex = 10, highlight = "NeoTreeSymbolicLinkTarget" },
                  { "clipboard", zindex = 10 },
                  { "bufnr", zindex = 10 },
                  { "pr", zindex = 20, align = "right" },
                  { "modified", zindex = 20, align = "right" },
                  { "diagnostics", zindex = 20, align = "right" },
                  { "git_status", zindex = 10, align = "right" },
                },
              },
            },
          }
        '';
      };
    };
  };

  keymaps = [
    { mode = "n"; key = "<leader>e"; action = "<cmd>Neotree toggle left<cr>"; options.desc = "File tree"; }
  ];
}
