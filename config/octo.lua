-- PR review helpers for the <leader>p* keymaps in octo.nix.

local function git_root()
  local root = vim.trim(vim.fn.system({ "git", "rev-parse", "--show-toplevel" }))
  if vim.v.shell_error ~= 0 or root == "" then
    return nil
  end
  return root
end

-- PR base branch via gh, falling back to main.
function _G.PrBase()
  local base = vim.trim(vim.fn.system({ "gh", "pr", "view", "--json", "baseRefName", "-q", ".baseRefName" }))
  if vim.v.shell_error ~= 0 or base == "" then
    base = "main"
  end
  return base
end

-- Commit the PR branched off from, i.e. what GitHub diffs against. Diffing against
-- origin/<base> directly would also list files that only changed on the base branch.
local function merge_base(root, base_branch)
  local base = "origin/" .. base_branch
  local mb = vim.trim(vim.fn.system({ "git", "-C", root or ".", "merge-base", base, "HEAD" }))
  if vim.v.shell_error ~= 0 or mb == "" then
    return base
  end
  return mb
end

function _G.PrMergeBase()
  return merge_base(git_root(), PrBase())
end

--------------------------------------------------------------------------------
-- PR state for the neo-tree "pr" column and inline comments.
-- Keys are absolute paths.
--------------------------------------------------------------------------------
local Pr = {
  ns = vim.api.nvim_create_namespace("pr_comments"),
  files = {}, -- path -> git status letter vs merge-base (A/M/D/T)
  dirs = {}, -- dir -> true if anything below it changed
  comments = {}, -- file or dir -> { open = n, resolved = n }
  qf = {}, -- every thread, for the list picker
  threads = {}, -- threads with a valid line: { abs, l1, l2, comments }, for editing
  show_resolved = false, -- resolved threads inline? (always in the list)
}
_G.Pr = Pr

-- Comments render as lines under the code (lsp_lines handler), only for this
-- namespace; the global (LSP) diagnostic config stays as it is.
vim.diagnostic.config({ virtual_lines = true, virtual_text = false, underline = false, signs = true }, Pr.ns)

-- Comments are attached to files before they're opened; Neovim doesn't draw them
-- when such a buffer is loaded later, so do it on open.
vim.api.nvim_create_autocmd("BufWinEnter", {
  group = vim.api.nvim_create_augroup("PrComments", { clear = true }),
  callback = function(ev)
    if vim.diagnostic.is_enabled({ ns_id = Pr.ns }) and #vim.diagnostic.get(ev.buf, { namespace = Pr.ns }) > 0 then
      vim.diagnostic.show(Pr.ns, ev.buf)
    end
  end,
})

local function refresh_tree()
  local ok, manager = pcall(require, "neo-tree.sources.manager")
  if ok then
    pcall(manager.refresh, "filesystem")
  end
end

local function each_parent(root, path, fn)
  local dir = vim.fs.dirname(path)
  while dir and #dir >= #root do
    fn(dir)
    if dir == root then
      break
    end
    dir = vim.fs.dirname(dir)
  end
end

-- Files changed vs the merge-base, committed and uncommitted (untracked files
-- are left to neo-tree's own git column).
function Pr.load_files(base)
  local root = git_root()
  if not root then
    return
  end
  local out = vim.fn.systemlist({ "git", "-C", root, "diff", "--name-status", "--no-renames", base or PrMergeBase() })
  Pr.files, Pr.dirs = {}, {}
  if vim.v.shell_error ~= 0 then
    return
  end
  for _, l in ipairs(out) do
    local status, path = l:match("^(%a)%S*\t(.+)$")
    if status then
      local abs = root .. "/" .. path
      Pr.files[abs] = status
      each_parent(root, abs, function(d)
        Pr.dirs[d] = true
      end)
    end
  end
  refresh_tree()
end

local function shorten(body)
  local lines = {}
  for line in (body or ""):gsub("\r", ""):gmatch("[^\n]+") do
    if #lines == 4 then
      table.insert(lines, "…")
      break
    end
    table.insert(lines, #line > 160 and (line:sub(1, 157) .. "...") or line)
  end
  return lines
end

function Pr.apply_comments(root, number, threads)
  vim.diagnostic.reset(Pr.ns)
  Pr.comments, Pr.qf, Pr.threads = {}, {}, {}
  Pr.loaded = true
  local per_buf = {}

  for _, t in ipairs(threads) do
    local abs = root .. "/" .. t.path
    local tags = {}
    if t.isResolved then
      table.insert(tags, "resolved")
    end
    if t.isOutdated then
      table.insert(tags, "outdated")
    end
    if t.diffSide == "LEFT" then
      table.insert(tags, "on removed lines")
    end
    local pending = false
    for _, c in ipairs(t.comments.nodes) do
      pending = pending or c.state == "PENDING"
    end
    if pending then
      table.insert(tags, "pending")
    end
    local tag = #tags > 0 and ("[" .. table.concat(tags, ", ") .. "] ") or ""

    local msg = {}
    for i, c in ipairs(t.comments.nodes) do
      local body = shorten(c.body)
      body[1] = ("%s@%s: %s"):format(i > 1 and "  ↳ " or tag, c.author and c.author.login or "ghost", body[1] or "")
      vim.list_extend(msg, body)
    end
    local first = (msg[1] or ""):gsub("^%s+", "")

    local lnum = t.line or t.originalLine or 1
    table.insert(Pr.qf, { filename = abs, lnum = lnum, text = first, user_data = { pending = pending } })

    local key = t.isResolved and "resolved" or "open"
    local function count(p)
      Pr.comments[p] = Pr.comments[p] or { open = 0, resolved = 0 }
      Pr.comments[p][key] = Pr.comments[p][key] + 1
    end
    count(abs)
    each_parent(root, abs, count)

    -- Inline only where the line number is still valid in the checked-out file.
    if t.line and t.diffSide == "RIGHT" and not t.isOutdated then
      table.insert(Pr.threads, { abs = abs, l1 = t.startLine or t.line, l2 = t.line, comments = t.comments.nodes })
    end
    if t.line and t.diffSide == "RIGHT" and not t.isOutdated and (Pr.show_resolved or not t.isResolved) then
      local bufnr = vim.fn.bufadd(abs)
      per_buf[bufnr] = per_buf[bufnr] or {}
      table.insert(per_buf[bufnr], {
        lnum = (t.startLine or t.line) - 1,
        end_lnum = t.line - 1,
        col = 0,
        severity = t.isResolved and vim.diagnostic.severity.HINT or vim.diagnostic.severity.INFO,
        source = "PR #" .. number,
        message = table.concat(msg, "\n"),
      })
    end
  end

  for bufnr, d in pairs(per_buf) do
    vim.diagnostic.set(Pr.ns, bufnr, d)
  end
  refresh_tree()
  vim.notify(("PR #%s: %d review threads loaded"):format(number, #threads))
end

local THREADS_QUERY = [[
query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $number) {
      reviewThreads(first: 100) {
        nodes {
          path line startLine originalLine diffSide isResolved isOutdated
          comments(first: 50) { nodes { id author { login } body state viewerCanUpdate } }
        }
      }
    }
  }
}]]

-- Fetch the review threads of the current branch's PR (async).
function Pr.load_comments(on_done)
  local root = git_root()
  if not root then
    return
  end
  local function fail(msg)
    vim.schedule(function()
      vim.notify(msg, vim.log.levels.WARN)
    end)
  end
  vim.system({ "gh", "pr", "view", "--json", "number", "-q", ".number" }, { cwd = root, text = true }, function(pr)
    local number = vim.trim(pr.stdout or "")
    if pr.code ~= 0 or number == "" then
      return fail("No PR found for this branch")
    end
    vim.system({
      "gh", "api", "graphql",
      "-F", "owner={owner}", "-F", "repo={repo}", "-F", "number=" .. number,
      "-f", "query=" .. THREADS_QUERY,
    }, { cwd = root, text = true }, function(res)
      if res.code ~= 0 then
        return fail("gh api failed: " .. (res.stderr or ""))
      end
      vim.schedule(function()
        local ok, data = pcall(vim.json.decode, res.stdout)
        local threads = ok and vim.tbl_get(data, "data", "repository", "pullRequest", "reviewThreads", "nodes")
        if not threads then
          return vim.notify("Unexpected reply from GitHub", vim.log.levels.WARN)
        end
        Pr.apply_comments(root, number, threads)
        if on_done then
          on_done()
        end
      end)
    end)
  end)
end

function Pr.toggle_inline()
  local on = not vim.diagnostic.is_enabled({ ns_id = Pr.ns })
  vim.diagnostic.enable(on, { ns_id = Pr.ns })
  vim.notify("PR comments inline: " .. (on and "on" or "off"))
end

-- Every thread (incl. resolved/outdated) in a picker; loads them first if needed.
-- pending_only: just your unsubmitted comments (always re-fetched).
function Pr.list(pending_only)
  local function show()
    local items = vim.tbl_filter(function(i)
      return not pending_only or i.user_data.pending
    end, Pr.qf)
    if #items == 0 then
      return vim.notify(pending_only and "No pending comments" or "No review comments", vim.log.levels.INFO)
    end
    vim.fn.setqflist({}, " ", { title = pending_only and "PR pending comments" or "PR comments", items = items })
    require("telescope.builtin").quickfix()
  end
  if #Pr.qf > 0 and not pending_only then
    show()
  else
    Pr.load_comments(show)
  end
end

--------------------------------------------------------------------------------
-- Commenting from a normal buffer. Comments go into your pending review on
-- GitHub (the same one octo uses), show up inline as [pending], and are sent
-- with <leader>pS. Inside octo's review diff, octo's own commenting is used.
--------------------------------------------------------------------------------

-- Current branch's PR: { id, number, headRefOid, baseRefName } (sync).
local function pr_info(root)
  local res = vim.system({ "gh", "pr", "view", "--json", "id,number,headRefOid,baseRefName" }, { cwd = root, text = true }):wait()
  local ok, pr = pcall(vim.json.decode, res.stdout or "")
  if res.code ~= 0 or not ok or type(pr) ~= "table" or not pr.id then
    return nil
  end
  return pr
end

-- GitHub GraphQL via gh (async). Numbers are sent typed (-F), everything else as
-- plain strings (-f, so a body starting with "@" is never read as a file).
local function gql(root, query, vars, cb)
  local args = { "gh", "api", "graphql", "-f", "query=" .. query }
  for k, v in pairs(vars) do
    vim.list_extend(args, { type(v) == "number" and "-F" or "-f", k .. "=" .. tostring(v) })
  end
  vim.system(args, { cwd = root, text = true }, function(res)
    vim.schedule(function()
      local ok, data = pcall(vim.json.decode, res.stdout or "")
      ok = ok and type(data) == "table"
      local err = ok and data.errors and data.errors[1] and data.errors[1].message or nil
      if not err and res.code ~= 0 then
        err = vim.trim(res.stderr or "gh failed")
      end
      cb(err, ok and data.data or nil)
    end)
  end)
end

local PENDING_REVIEW = [[
query($pr: ID!) { node(id: $pr) { ... on PullRequest { reviews(states: [PENDING], first: 1) { nodes { id } } } } }]]
local START_REVIEW = [[
mutation($pr: ID!, $commit: GitObjectID!) {
  addPullRequestReview(input: { pullRequestId: $pr, commitOID: $commit }) { pullRequestReview { id } }
}]]
local ADD_THREAD = [[
mutation($review: ID!, $path: String!, $body: String!, $line: Int!, $startLine: Int, $startSide: DiffSide) {
  addPullRequestReviewThread(input: {
    pullRequestReviewId: $review, path: $path, body: $body,
    line: $line, side: RIGHT, startLine: $startLine, startSide: $startSide
  }) { thread { id } }
}]]
local SUBMIT_REVIEW = [[
mutation($review: ID!, $event: PullRequestReviewEvent!, $body: String) {
  submitPullRequestReview(input: { pullRequestReviewId: $review, event: $event, body: $body }) {
    pullRequestReview { state }
  }
}]]

-- Your pending review on the PR (pending reviews are only visible to their author);
-- with create = true one is started on the PR head if there is none.
local function with_pending_review(root, pr, create, cb)
  gql(root, PENDING_REVIEW, { pr = pr.id }, function(err, data)
    local id = not err and vim.tbl_get(data or {}, "node", "reviews", "nodes", 1, "id") or nil
    if err or id or not create then
      return cb(err, id)
    end
    gql(root, START_REVIEW, { pr = pr.id, commit = pr.headRefOid }, function(err2, d2)
      cb(err2, not err2 and vim.tbl_get(d2 or {}, "addPullRequestReview", "pullRequestReview", "id") or nil)
    end)
  end)
end

-- New-side line ranges GitHub accepts comments on: the diff hunks incl. 3 context lines.
local function diff_ranges(root, base, path)
  local ranges = {}
  for _, l in ipairs(vim.fn.systemlist({ "git", "-C", root, "diff", "-U3", "--no-color", base, "HEAD", "--", path })) do
    local s, c = l:match("^@@ %-%d+,?%d* %+(%d+),?(%d*) @@")
    if s then
      s, c = tonumber(s), c == "" and 1 or tonumber(c)
      if c > 0 then
        table.insert(ranges, { s, s + c - 1 })
      end
    end
  end
  return ranges
end

-- Bottom split to write a comment in (markdown). `:w` calls send(body, done), `q`
-- cancels. done(err, msg): closes the window on success; on error the window stays
-- so the text isn't lost.
local function compose(name, winbar, lines, insert, send)
  vim.cmd("botright 10new")
  local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  if not pcall(vim.api.nvim_buf_set_name, buf, "pr-comment://" .. name) then
    vim.api.nvim_buf_set_name(buf, ("pr-comment://%s (%d)"):format(name, buf))
  end
  vim.wo[win].winbar = winbar
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  vim.keymap.set("n", "q", "<cmd>bwipeout!<cr>", { buffer = buf, desc = "Cancel PR comment" })

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      local body = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
      if body == "" then
        return vim.notify("Empty comment, nothing sent", vim.log.levels.WARN)
      end
      vim.notify("Sending to GitHub ...")
      send(body, function(err, msg)
        if err then
          return vim.notify(err, vim.log.levels.ERROR)
        end
        if vim.api.nvim_buf_is_valid(buf) then
          vim.bo[buf].modified = false
          vim.api.nvim_buf_delete(buf, { force = true })
        end
        vim.notify(msg)
        Pr.load_comments()
      end)
    end,
  })
  if insert then
    vim.cmd("startinsert")
  end
end

local function open_compose(root, pr, path, l1, l2, suggest, src)
  local label = l1 == l2 and ("%s:%d"):format(path, l1) or ("%s:%d-%d"):format(path, l1, l2)
  local lines = { "" }
  if suggest then
    lines = { "", "```suggestion" }
    vim.list_extend(lines, vim.api.nvim_buf_get_lines(src, l1 - 1, l2, false))
    table.insert(lines, "```")
  end
  local winbar = (" PR #%s  %s  ·  :w adds it to your pending review  ·  q cancels"):format(pr.number, label)
  compose(label, winbar, lines, true, function(body, done)
    with_pending_review(root, pr, true, function(err, review)
      if err or not review then
        return done("Could not get your pending review: " .. (err or "unknown error"))
      end
      local vars = { review = review, path = path, body = body, line = l2 }
      if l1 ~= l2 then
        vars.startLine, vars.startSide = l1, "RIGHT"
      end
      gql(root, ADD_THREAD, vars, function(err2)
        if err2 then
          return done("GitHub rejected the comment: " .. err2)
        end
        done(nil, ("Added to your pending review: %s (<leader>pS to submit)"):format(label))
      end)
    end)
  end)
end

local UPDATE_COMMENT = [[
mutation($id: ID!, $body: String!) {
  updatePullRequestReviewComment(input: { pullRequestReviewCommentId: $id, body: $body }) {
    pullRequestReviewComment { id }
  }
}]]

-- In octo's review diff: open the thread on this line in the other split, focus it
-- and put the cursor on your comment. Octo threads are editable text; :w saves.
local function edit_in_octo_diff()
  vim.cmd("Octo review thread")
  local buffer = require("octo.utils").get_current_buffer()
  if vim.b.octo_diff_props or not buffer then
    return vim.notify("No comment thread on this line", vim.log.levels.WARN)
  end
  local target
  for _, c in ipairs(buffer.commentsMetadata or {}) do
    if c.viewerCanUpdate then
      target = c -- last comment of yours in the thread
    end
  end
  if not target then
    return vim.notify("None of these comments are yours (,cr replies)", vim.log.levels.INFO)
  end
  pcall(function()
    local ns = require("octo.constants").OCTO_COMMENT_NS
    local mark = vim.api.nvim_buf_get_extmark_by_id(buffer.bufnr, ns, target.extmark, {})
    vim.api.nvim_win_set_cursor(0, { mark[1] + 2, 0 }) -- first line of the comment body
  end)
  vim.notify("Edit your comment, then :w to save it on GitHub (q goes back to the diff)")
end

-- <leader>pC: edit your own comment on the current line (pending or submitted).
function Pr.edit()
  local has_octo, reviews = pcall(require, "octo.reviews")
  if has_octo and vim.b.octo_diff_props and reviews.get_current_review() then
    return edit_in_octo_diff()
  end
  if vim.bo.filetype == "octo" then
    return vim.notify("In octo buffers just change the comment text and :w", vim.log.levels.INFO)
  end
  if not Pr.loaded then
    return Pr.load_comments(Pr.edit)
  end
  local root = git_root()
  local abs, lnum = vim.api.nvim_buf_get_name(0), vim.fn.line(".")
  local mine = {}
  for _, t in ipairs(Pr.threads) do
    if t.abs == abs and lnum >= t.l1 and lnum <= t.l2 then
      for _, c in ipairs(t.comments) do
        if c.viewerCanUpdate then
          table.insert(mine, { c = c, label = ("%s:%d"):format(abs:sub(#(root or "") + 2), t.l2) })
        end
      end
    end
  end
  if #mine == 0 then
    return vim.notify("No comment of yours on this line (<leader>pi to reload comments)", vim.log.levels.WARN)
  end

  local function open(item)
    local c = item.c
    local winbar = (" Edit @%s's comment  %s  ·  :w saves it on GitHub  ·  q cancels"):format(
      c.author and c.author.login or "you",
      item.label
    )
    compose(item.label .. " (edit)", winbar, vim.split((c.body:gsub("\r", "")), "\n"), false, function(body, done)
      gql(root, UPDATE_COMMENT, { id = c.id, body = body }, function(err)
        if err then
          return done("Could not update the comment: " .. err)
        end
        done(nil, "Comment updated: " .. item.label)
      end)
    end)
  end

  if #mine == 1 then
    return open(mine[1])
  end
  vim.ui.select(mine, {
    prompt = "Edit which comment?",
    format_item = function(item)
      return (item.c.body:gsub("%s+", " ")):sub(1, 80)
    end,
  }, function(item)
    if item then
      open(item)
    end
  end)
end

-- <leader>pc / <leader>ps: comment (or suggest a change) on the current line or
-- visual selection.
function Pr.comment(suggest)
  local l1, l2 = vim.fn.line("."), vim.fn.line(".")
  if vim.fn.mode():match("[vV\22]") then
    l1, l2 = vim.fn.line("v"), vim.fn.line(".")
    if l1 > l2 then
      l1, l2 = l2, l1
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
  end

  -- Inside octo's review diff octo does it (it also handles the old/left side).
  local has_octo, reviews = pcall(require, "octo.reviews")
  if has_octo and vim.b.octo_diff_props and reviews.get_current_review() then
    return vim.cmd(("%d,%dOcto comment %s"):format(l1, l2, suggest and "suggest" or "add"))
  end

  local function fail(msg)
    vim.notify(msg, vim.log.levels.WARN)
  end
  local src = vim.api.nvim_get_current_buf()
  local abs = vim.api.nvim_buf_get_name(src)
  local root = git_root()
  if not root or abs:sub(1, #root + 1) ~= root .. "/" then
    return fail("Not a file in this git repo")
  end
  local path = abs:sub(#root + 2)
  local pr = pr_info(root)
  if not pr then
    return fail("No PR found for this branch")
  end

  -- GitHub places the comment by line number in the PR's head commit, so the
  -- buffer must show exactly that version of the file.
  local head = vim.trim(vim.fn.system({ "git", "-C", root, "rev-parse", "HEAD" }))
  if head ~= pr.headRefOid then
    return fail(("Your checkout (%s) is not the PR head (%s): pull or push first"):format(head:sub(1, 8), pr.headRefOid:sub(1, 8)))
  end
  vim.fn.system({ "git", "-C", root, "diff", "--quiet", "HEAD", "--", path })
  if vim.v.shell_error ~= 0 or vim.bo[src].modified then
    return fail(path .. " has uncommitted changes, so its line numbers don't match the PR")
  end
  local inside = false
  for _, r in ipairs(diff_ranges(root, merge_base(root, pr.baseRefName), path)) do
    inside = inside or (l1 >= r[1] and l2 <= r[2])
  end
  if not inside then
    return fail(("%s:%d-%d is outside the PR diff (GitHub only takes comments on changed lines and the 3 lines around them)"):format(path, l1, l2))
  end

  open_compose(root, pr, path, l1, l2, suggest, src)
end

-- <leader>pS: submit your pending review (octo's submit window inside an octo review).
function Pr.submit()
  local has_octo, reviews = pcall(require, "octo.reviews")
  local current = has_octo and reviews.get_current_review()
  if current and current.id ~= -1 then
    return vim.cmd("Octo review submit")
  end
  local root = git_root()
  local pr = root and pr_info(root)
  if not pr then
    return vim.notify("No PR found for this branch", vim.log.levels.WARN)
  end
  with_pending_review(root, pr, false, function(err, review)
    if err then
      return vim.notify(err, vim.log.levels.ERROR)
    end
    if not review then
      return vim.notify("You have no pending review on PR #" .. pr.number, vim.log.levels.WARN)
    end
    vim.ui.select({ "COMMENT", "APPROVE", "REQUEST_CHANGES" }, { prompt = "Submit review on PR #" .. pr.number .. " as" }, function(event)
      if not event then
        return
      end
      vim.ui.input({ prompt = "Review summary (optional): " }, function(body)
        if body == nil then
          return
        end
        gql(root, SUBMIT_REVIEW, { review = review, event = event, body = body }, function(err2)
          if err2 then
            return vim.notify("Submit failed: " .. err2, vim.log.levels.ERROR)
          end
          vim.notify(("Review submitted on PR #%s (%s)"):format(pr.number, event))
          Pr.load_comments()
        end)
      end)
    end)
  end)
end

-- <leader>pp: octo's pending-comments list inside an octo review, ours elsewhere.
function Pr.pending()
  local has_octo, reviews = pcall(require, "octo.reviews")
  local current = has_octo and reviews.get_current_review()
  if current and current.id ~= -1 then
    return vim.cmd("Octo review comments")
  end
  Pr.list(true)
end

-- Line-number colours (gitsigns) in every buffer: PR base vs normal git changes.
Pr.gutter_on = false
function Pr.gutter(on, base)
  local ok, gs = pcall(require, "gitsigns")
  if not ok then
    return
  end
  if on == nil then
    on = not Pr.gutter_on
  end
  Pr.gutter_on = on
  if on then
    base = base or PrMergeBase()
    gs.change_base(base, true)
    vim.notify("Gutter: changes in this PR (vs " .. base:sub(1, 8) .. ")")
  else
    gs.reset_base(true)
    vim.notify("Gutter: uncommitted changes")
  end
end

-- PR mode: changed files + comment counts in the tree, PR diff in the gutter,
-- review comments inline. Safe to call again to refresh.
function Pr.enter()
  local base = PrMergeBase()
  Pr.load_files(base)
  Pr.gutter(true, base)
  Pr.load_comments()
end

function Pr.tree()
  Pr.enter()
  vim.cmd("Neotree filesystem reveal toggle left")
end

-- neo-tree component: "● 2" style marker per file/dir.
local status_hl = {
  A = "NeoTreeGitAdded",
  M = "NeoTreeGitModified",
  D = "NeoTreeGitDeleted",
  T = "NeoTreeGitModified",
}
function Pr.neotree_component(_, node, _)
  local out = {}
  local c = Pr.comments[node.path]
  if c and (c.open > 0 or (Pr.show_resolved and c.resolved > 0)) then
    local n = c.open > 0 and c.open or c.resolved
    -- "\239\129\181" = nerd-font comment icon (U+F075)
    table.insert(out, { text = " \239\129\181 " .. n, highlight = c.open > 0 and "DiagnosticInfo" or "Comment" })
  end
  if node.type == "directory" then
    if Pr.dirs[node.path] then
      table.insert(out, { text = " ●", highlight = "NeoTreeGitModified" })
    end
  elseif Pr.files[node.path] then
    local s = Pr.files[node.path]
    table.insert(out, { text = " PR:" .. s, highlight = status_hl[s] or "NeoTreeGitModified" })
  end
  if #out > 0 then
    table.insert(out, { text = " " })
  end
  return out
end
