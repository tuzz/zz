lua << EOF
local build_job, build_pending, build_buffer
local full_build_timer = vim.uv.new_timer()

-- Show build errors in the quickfix list or close it again once a build succeeds.
local function finish(flag, code, output)
  build_job = nil
  if code == 0 then
    vim.api.nvim_echo({{"  Built ", "Normal"}, {flag, "Normal"}}, false, {})
    if vim.fn.getqflist({ title = 0 }).title == "Build errors" then vim.cmd("cclose") end -- Leave other lists open, e.g. clicked entities.
  else
    local items = vim.fn.getqflist({ lines = vim.split(output, "\n") }).items -- Parse with 'errorformat' without replacing the list yet.
    vim.fn.setqflist({}, "r", { title = "Build errors", items = vim.tbl_filter(function(e) return e.valid == 1 end, items) })
    vim.cmd("copen")
    vim.cmd("wincmd p")
  end
end

local function build_now(flag)
  vim.cmd("write")

  build_pending = nil                               -- This supersedes anything the arrow keys queued.
  while build_job do vim.fn.jobwait({build_job}) end -- Never run two build_debug processes at once, including a full build that on_exit starts.
  full_build_timer:stop()                           -- Including a full build that on_exit queued.

  local output = vim.fn.system("./scripts/build_debug " .. vim.fn.shellescape(flag) .. " 2>&1") -- Compiler errors go to stderr.
  finish(flag, vim.v.shell_error, output)
  return vim.v.shell_error == 0
end

-- Build only the changed entities while arrow keys are held, then do the full build once they're released.
local function build(flag, is_full_build)
  full_build_timer:stop() -- A key press cancels the full build if it hasn't started yet.
  if build_job then build_pending = flag return end -- One build at a time, debounce the rest.
  build_pending = nil

  -- Write when a build starts, not per key press, which queued held keys, and skip fsync (~7ms) and, until the full build, the undo file (~18ms).
  vim.api.nvim_buf_call(build_buffer, function() -- The edited buffer might not be current anymore, e.g. after :copen.
    local fsync, undodir = vim.o.fsync, vim.o.undodir
    vim.o.fsync, vim.o.undodir = false, is_full_build and undodir or "" -- Rather than turning off 'undofile', which rereads the undo file when turned back on.
    local ok, err = pcall(vim.cmd, "write")
    vim.o.fsync, vim.o.undodir = fsync, undodir
    if not ok then error(err, 0) end
  end)

  local output = {}
  local function collect(_, data) for _, line in ipairs(data or {}) do table.insert(output, line) end end

  build_job = vim.fn.jobstart({"./scripts/build_debug", flag, not is_full_build and "--changed-only" or nil}, {
    on_stdout = collect,
    on_stderr = collect,
    on_exit = function(_, code)
      if is_full_build then
        finish(flag, code, table.concat(output, "\n"))
        if build_pending then build(build_pending) end
      else
        build_job = nil
        if code == 0 and build_pending then build(build_pending)
        elseif code == 0 then full_build_timer:start(2000, 0, vim.schedule_wrap(function() build(flag, true) end)) -- Wait in case another arrow key is pressed soon, since the full build blocks and is slower.
        else build(build_pending or flag, true) end -- Exit 2 means a full build is needed.
      end
    end,
  })
end

_G.build_project = function(flag) build_buffer = vim.api.nvim_get_current_buf() build(flag) end -- entities.vim rebuilds after each edit.
_G.build_now = build_now -- dap.vim rebuilds without sanitizers before <leader>r launches the game.

vim.keymap.set("n", "<leader>w", function() build_now("minimal.") end)
vim.keymap.set("n", "<leader>W", function() vim.fn.delete("build/debug/main") build_now("default.") end)
vim.keymap.set("n", "<leader>F", function() vim.fn.delete("build/debug/main") vim.fn.delete("assets/shaders", "rf") build_now("full.") end)
EOF

nmap <leader>p :7split \| terminal bash -c './scripts/flamegraph; exit'<cr>
nmap <leader>P :7split \| terminal bash -c './scripts/instruments; exit'<cr>
au TermClose * if !v:event.status | close | endif
