{ ... }:
{
  # All of octo's in-buffer maps hang off <localleader> (default "\").
  # "," is free here: hop.nix replaces f/F/t/T, so ","/";" have nothing to repeat.
  globals.maplocalleader = ",";

  plugins.octo = {
    enable = true;
    settings = {
      picker = "telescope";
      # Right side of a review = your real checked-out file (when on the PR branch):
      # LSP, gd, K, <leader>co outline all work, and that buffer accepts review comments.
      # Octo offers to `gh pr checkout` when you start a review on another branch.
      use_local_fs = true;
      file_panel.size = 12;
    };
  };

  # Tree of the PR's changed files. Diffview can't talk to GitHub;
  # <leader>pc (octo.lua) posts comments from its right-hand (local) side.
  plugins.diffview = {
    enable = true;
    settings = {
      enhanced_diff_hl = true;
      file_panel = {
        listing_style = "tree";
        tree_options.flatten_dirs = true;
      };
    };
  };

  # neo-tree itself (incl. the "pr" column fed from octo.lua) lives in neo-tree.nix.

  # Changed lines in normal buffers, shown by colouring the line number
  # (signcolumn = "number", so real signs would hide the numbers).
  # Default base is the index (= uncommitted changes); <leader>pd / <leader>pi
  # switch every buffer to the PR's merge-base.
  plugins.gitsigns = {
    enable = true;
    settings = {
      signcolumn = false;
      numhl = true;
    };
  };

  extraConfigLua = builtins.readFile ./octo.lua;

  keymaps = [
    # --- PR level -----------------------------------------------------------
    { mode = "n"; key = "<leader>pl"; action = "<cmd>Octo pr list<cr>"; options.desc = "PR: list"; }
    { mode = "n"; key = "<leader>pr"; action = "<cmd>Octo review<cr>"; options.desc = "PR: start/resume review"; }
    { mode = "n"; key = "<leader>pb"; action = "<cmd>Octo review browse<cr>"; options.desc = "PR: browse diff (no review)"; }
    { mode = "n"; key = "<leader>pp"; action.__raw = "function() Pr.pending() end"; options.desc = "PR: pending comments"; }
    { mode = "n"; key = "<leader>pS"; action.__raw = "function() Pr.submit() end"; options.desc = "PR: submit review"; }

    # --- comment from any buffer (goes into your pending review) ---------------
    { mode = [ "n" "x" ]; key = "<leader>pc"; action.__raw = "function() Pr.comment(false) end"; options.desc = "PR: comment here"; }
    { mode = [ "n" "x" ]; key = "<leader>ps"; action.__raw = "function() Pr.comment(true) end"; options.desc = "PR: suggest change here"; }
    { mode = "n"; key = "<leader>pC"; action.__raw = "function() Pr.edit() end"; options.desc = "PR: edit my comment on this line"; }

    # --- threads (moved off <leader>t*, which is floaterm) ---------------------
    { mode = "n"; key = "<leader>px"; action = "<cmd>Octo thread resolve<cr>"; options.desc = "PR: resolve thread"; }
    { mode = "n"; key = "<leader>pX"; action = "<cmd>Octo thread unresolve<cr>"; options.desc = "PR: unresolve thread"; }

    # --- file tree of the PR (diffview), right side = local files --------------
    {
      mode = "n";
      key = "<leader>pt";
      action.__raw = ''function() vim.cmd("DiffviewOpen origin/" .. PrBase() .. "...HEAD --imply-local") end'';
      options.desc = "PR: changed-files tree vs base";
    }
    { mode = "n"; key = "<leader>pq"; action = "<cmd>DiffviewClose<cr>"; options.desc = "PR: close diff tree"; }

    # --- project tree with PR changes + comment counts (neo-tree) --------------
    { mode = "n"; key = "<leader>pe"; action.__raw = "function() Pr.tree() end"; options.desc = "PR: project tree with PR changes"; }

    # --- existing review comments inline (diagnostics; ]d / [d to jump) --------
    { mode = "n"; key = "<leader>pi"; action.__raw = "function() Pr.enter() end"; options.desc = "PR: (re)load PR mode (gutter, tree, comments)"; }
    { mode = "n"; key = "<leader>ph"; action.__raw = "function() Pr.toggle_inline() end"; options.desc = "PR: hide/show inline comments"; }
    { mode = "n"; key = "<leader>pI"; action.__raw = "function() Pr.list() end"; options.desc = "PR: list all comments"; }

    # --- changed lines in normal buffers (gitsigns) ---------------------------
    { mode = "n"; key = "<leader>pd"; action.__raw = "function() Pr.gutter() end"; options.desc = "PR: gutter PR diff / uncommitted"; }
    { mode = "n"; key = "<leader>pv"; action.__raw = ''function() require("gitsigns").preview_hunk_inline() end''; options.desc = "PR: show old version of this change"; }
    {
      mode = "n";
      key = "]c";
      action.__raw = ''function() if vim.wo.diff then vim.cmd.normal({ "]c", bang = true }) else require("gitsigns").nav_hunk("next") end end'';
      options.desc = "Next change";
    }
    {
      mode = "n";
      key = "[c";
      action.__raw = ''function() if vim.wo.diff then vim.cmd.normal({ "[c", bang = true }) else require("gitsigns").nav_hunk("prev") end end'';
      options.desc = "Previous change";
    }
  ];
}
