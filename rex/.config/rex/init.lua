-- zsh doesn't report its directory (OSC 7), so read the foreground process's cwd
local function cwd_of(block_id, session_id)
  local p = rex.block.call("com.superlogical.terminal", "process", { block_id = block_id, session_id = session_id })
  return p and p.foreground and p.foreground.cwd
end

local function shell(options)
  return rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = options }
end

for name, s in pairs({ split_right = { "horizontal", "Split Right Here" }, split_down = { "vertical", "Split Down Here" } }) do
  rex.action{
    name = name,
    title = s[2],
    run = function(ctx)
      rex.session.new_split{
        session_id = ctx.session_id, anchor_id = ctx.block_id, direction = s[1],
        side = "after", focus = true, layout = shell{ cwd = cwd_of(ctx.block_id) },
      }
    end,
  }
end

local function popup(name, title, w, h, command)
  rex.action{
    name = name,
    title = title,
    run = function(ctx)
      rex.session.new_layer{
        session_id = ctx.session_id, bounds = { (1 - w) / 2, (1 - h) / 2, w, h }, focus = true,
        -- homebrew is only on PATH via .zshrc, which command shells don't read
        layout = shell{ command = command(ctx), cwd = cwd_of(ctx.block_id), path_prepend = { "/opt/homebrew/bin" } },
      }
    end,
  }
end

popup("lazygit", "Lazygit", 0.9, 0.9, function() return { "lazygit" } end)
popup("extrakto", "Extrakto", 0.8, 0.6, function(ctx)
  return { "sh", os.getenv("HOME") .. "/.config/rex/extrakto.sh", ctx.block_id }
end)

-- exec, session and block calls return nil, err instead of raising
local function must(result, err)
  if err ~= nil then error(err, 0) end
  return result
end

-- interactive: claude and the tools it runs need the PATH from .zshrc
local function claude(cwd)
  return shell{ command = { "claude" }, interactive = true, cwd = cwd }
end

local function window_of(block_id)
  for _, window in ipairs(must(rex.session.view{}).windows) do
    for _, layer in ipairs(window.layers) do
      for _, block in ipairs(layer.blocks) do
        if block.block_id == block_id then return window end
      end
    end
  end
  error("pane not found in this session", 0)
end

local zoxide = "/opt/homebrew/bin/zoxide"

-- Returns project paths, most used first, and each path's session name.
local function project_dirs()
  local projects = os.getenv("HOME") .. "/projects"
  local dirs, names, count = {}, {}, {}
  local function add(dir)
    if names[dir] then return end
    names[dir] = dir:match("[^/]+$") or dir
    count[names[dir]] = (count[names[dir]] or 0) + 1
    dirs[#dirs + 1] = dir
  end
  for dir in must(rex.exec{ zoxide, "query", "-l" }).stdout:gmatch("[^\n]+") do add(dir) end
  local repos = must(rex.exec{
    "find", projects, projects .. "/alent-services", "-mindepth", "2", "-maxdepth", "2", "-name", ".git",
  })
  for dir in repos.stdout:gmatch("([^\n]+)/%.git") do add(dir) end
  for _, dir in ipairs(dirs) do
    if count[names[dir]] > 1 then names[dir] = dir:match("[^/]+/[^/]+$") or dir end
  end
  return dirs, names
end

rex.action{
  name = "projects",
  title = "Open Project…",
  args = { dir = "string?" },
  run = function(ctx, args)
    local dirs, names = project_dirs()
    local dir = args.dir
    if not dir then
      local items = {}
      for i, d in ipairs(dirs) do items[i] = { id = d, title = names[d], subtitle = d, icon = "folder" } end
      dir = rex.ui.pick{ title = "Open project", items = items }
      if not dir then return end
    end
    local name = names[dir] or dir:match("[^/]+$")

    local open, last = {}, 0
    for _, s in ipairs(must(rex.call("session.list")).sessions) do
      local suffix = s.label:sub(#name + 1)
      local n = suffix == "" and 1 or tonumber(suffix:match("^%-(%d+)$"))
      if s.label:sub(1, #name) == name and n then
        open[#open + 1] = { id = s.session_id, title = s.label, icon = "terminal" }
        last = math.max(last, n)
      end
    end

    local session_id = "new"
    if #open > 0 then
      open[#open + 1] = { id = "new", title = "New session", icon = "plus" }
      session_id = rex.ui.pick{ title = name, items = open }
      if not session_id then return end
    end
    if session_id == "new" then
      session_id = must(rex.call("session.create", {
        label = last == 0 and name or name .. "-" .. (last + 1),
        initial_windows = { { layout = rex.layout.horizontal(0.5, claude(dir), shell{ cwd = dir }) } },
      })).session_id
      -- the new shell starts in dir without a cd, so zoxide wouldn't count the visit
      rex.exec{ zoxide, "add", dir }
    end
    rex.client.queue("session.select", { session_id = session_id })
  end,
}

rex.action{
  name = "worktree_agent",
  title = "Claude in New Worktree…",
  args = { branch = "string?" },
  run = function(ctx, args)
    local branch = args.branch or rex.ui.input{ title = "New worktree branch", confirm = "Create worktree" }
    if not branch or branch == "" then return end
    local cwd = cwd_of(ctx.block_id)
    if not cwd then error("can't tell which directory this pane is in", 0) end
    local function git(...)
      local r = must(rex.exec({ "git", ... }, { cwd = cwd }))
      if not r.ok then error(r.stderr, 0) end
      return r.stdout
    end
    -- the first entry is the main repo, so running this inside a worktree doesn't nest
    local repo = git("worktree", "list", "--porcelain"):match("^worktree ([^\n]+)")
    local path = repo .. "-wt/" .. branch
    git("worktree", "add", "-b", branch, path, "HEAD")
    must(rex.session.new_window{ window_label = branch, layout = claude(path) })
  end,
}

rex.action{
  name = "open_port",
  title = "Open Dev Server",
  run = function(ctx)
    local items, seen = {}, {}
    for _, layer in ipairs(window_of(ctx.block_id).layers) do
      for _, block in ipairs(layer.blocks) do
        if block.creator_name == "com.superlogical.terminal" then
          local r = must(rex.block.call("com.superlogical.terminal", "ports", { block_id = block.block_id }))
          for _, p in ipairs(r.ports) do
            -- one server often listens on both IPv4 and IPv6
            if not seen[p.port] then
              seen[p.port] = true
              items[#items + 1] = { id = tostring(p.port), title = "localhost:" .. p.port, icon = "globe" }
            end
          end
        end
      end
    end
    if #items == 0 then error("no listening ports in this tab", 0) end
    local port = #items == 1 and items[1].id or rex.ui.pick{ title = "Open dev server", items = items }
    if port then rex.client.queue("client.url.open", { url = "http://localhost:" .. port }) end
  end,
}

rex.action{
  name = "last_tab",
  title = "Last Tab",
  run = function(ctx)
    local prev = must(rex.call("focus_history.reverse", {
      session_id = ctx.session_id, not_window_id = window_of(ctx.block_id).window_id,
    }))
    if not prev.reversed then error("no previous tab", 0) end
    -- reverse moves the server's focus, but the app doesn't reliably show the new tab
    rex.client.queue("session.select", { session_id = prev.session_id, window_id = prev.window_id })
  end,
}

-- Lists panes whose program reports a status, the ones that need attention first.
-- Rex's own pane.view_activity doesn't open from a key sequence.
local function running_agents()
  local order = { blocked = 1, error = 2, done = 3, working = 4 }
  local terminal = "com.superlogical.terminal"
  local agents = {}
  for _, s in ipairs(must(rex.call("session.list")).sessions) do
    -- an action starts out attached to its own session only
    must(rex.call("session.attach", { session_id = s.session_id }))
    for _, window in ipairs(must(rex.session.view{ session_id = s.session_id }).windows) do
      for _, layer in ipairs(window.layers) do
        for _, block in ipairs(layer.blocks) do
          local target = { session_id = s.session_id, block_id = block.block_id }
          local status = block.creator_name == terminal and rex.block.call(terminal, "program_status", target)
          local record = status and status.records[1]
          if record then
            local title = rex.block.call(terminal, "title", target)
            agents[#agents + 1] = {
              rank = order[record.state] or 5, session_id = s.session_id, window_id = window.window_id,
              item = {
                id = block.block_id, title = title and title.title or record.app,
                subtitle = s.label .. " · " .. (cwd_of(block.block_id, s.session_id) or ""),
                detail = record.state, icon = "terminal",
              },
            }
          end
        end
      end
    end
  end
  table.sort(agents, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.item.id < b.item.id
  end)
  return agents
end

rex.action{
  name = "agents",
  title = "Show Running Agents…",
  run = function()
    local items, by_id = {}, {}
    for i, agent in ipairs(running_agents()) do
      items[i] = agent.item
      by_id[agent.item.id] = agent
    end
    if #items == 0 then error("no agents running", 0) end
    local id = rex.ui.pick{ title = "Running agents", items = items }
    if not id then return end
    local agent = by_id[id]
    must(rex.session.focus_block{ session_id = agent.session_id, block_id = id })
    rex.client.queue("session.select", { session_id = agent.session_id, window_id = agent.window_id })
  end,
}

rex.bind("cmd+k", "com.superlogical.terminal.clear")
rex.bind("shift+cmd+k", "session.switch")

rex.bind("ctrl+space>ctrl+space", "pane.send_key", { key = "ctrl+space" })

rex.bind("ctrl+space>-", "split_down")

rex.bind("ctrl+space>r", "client.config.reload")
rex.mode("resize", { exclusive = true })
rex.bind("resize/enter", "client.mode.exit")
rex.bind("resize/escape", "client.mode.exit")
rex.bind("ctrl+space>shift+r", "client.mode.enter", { name = "resize" })
rex.bind("resize/left", "pane.resize", { direction = "left" })
rex.bind("resize/down", "pane.resize", { direction = "down" })
rex.bind("resize/up", "pane.resize", { direction = "up" })
rex.bind("resize/right", "pane.resize", { direction = "right" })
rex.bind("ctrl+space>shift+\\", "split_right")
rex.bind("ctrl+h", "pane.focus", { direction = "left" })
rex.bind("ctrl+j", "pane.focus", { direction = "down" })
rex.bind("ctrl+k", "pane.focus", { direction = "up" })
rex.bind("ctrl+l", "pane.focus", { direction = "right" })
rex.bind("ctrl+space>f", "session.switch")

rex.bind("ctrl+space>c", "client.tab.new")
rex.bind("ctrl+space>n", "client.tab.next")
rex.bind("ctrl+space>p", "client.tab.previous")
for i = 1, 9 do rex.bind("ctrl+space>" .. i, "client.tab.goto", { index = i }) end
rex.bind("ctrl+space>x", "pane.close")
rex.bind("ctrl+space>z", "pane.zoom")

rex.bind("ctrl+space>g", "lazygit")
rex.bind("ctrl+space>tab", "extrakto")
rex.bind("ctrl+space>l", "last_tab")
rex.bind("ctrl+space>[", "pane.copy_mode.enter")
rex.bind("resize/h", "pane.resize", { direction = "left" })
rex.bind("resize/j", "pane.resize", { direction = "down" })
rex.bind("resize/k", "pane.resize", { direction = "up" })
rex.bind("resize/l", "pane.resize", { direction = "right" })
rex.bind("ctrl+space>,", "client.tab.rename")
rex.bind("ctrl+space>shift+4", "session.rename")
rex.bind("ctrl+space>shift+1", "pane.move_to_new_tab")
rex.bind("ctrl+space>shift+7", "client.tab.close")
rex.bind("ctrl+space>space", "pane.balance")
rex.bind("ctrl+space>o", "projects")
rex.bind("ctrl+space>w", "worktree_agent")
rex.bind("ctrl+space>b", "open_port")
rex.bind("ctrl+space>s", "pane.new_floating")
rex.bind("ctrl+space>shift+9", "session.previous")
rex.bind("ctrl+space>shift+0", "session.next")
rex.bind("ctrl+space>a", "agents")
