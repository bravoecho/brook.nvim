# Search isolation with a `vim.async` consumer

## Status

Proposed. The code on `main` is unchanged.

A prototype of steps 3 to 5 passed the live reproduction on the Neovim 0.13.0 release (23 December 2026). It was not committed, and step 3 quotes its main functions.

The prototype left these untested: an evicted quickfix list during a search, a missing rg, and step 6, which it didn't include.

**Next step**: step 1, starting with which Neovim version CI can install.

Requires Neovim 0.13. Support for Neovim 0.12 and earlier is dropped.

## Summary

Starting a search while another is streaming leaks the old search into the new one. The old search keeps writing into the new search's quickfix list, and its SIGTERM exit is reported as an error.

The cause is scheduling state shared at module level in `lua/brook/rg/exec.lua`: `active_rg_job_id`, `flush_timer` and `flush_scheduled`. Callbacks belonging to a replaced search act on whatever search is current.

The fix rewrites the consumer as one `vim.async` task per search. Replacing a search closes its task, which stops its rg process, cancels its pending flush, and turns its late callbacks into no-ops.

Two related defects are fixed alongside: appends going to whichever quickfix list is current, and a failed command discarding the running search's cancel function.

---

## Observed behaviour

### Live reproduction

Corpus: 300 files, each with 200 lines containing `alpha` and one line containing `beta`. Search A (`alpha`, `max_results = 50000`) starts; search B (`beta`) starts as soon as A has painted 10 entries.

Result, identical on Neovim 0.12.5 and 0.13 nightly:

```
setqflist rg alpha create    items=10
setqflist rg beta  create    items=1
setqflist rg beta  append    items=299
setqflist rg alpha append    items=674     <- A still writing after B started
notify: rg: exited with code 143           <- A's SIGTERM reported as ERROR
current list title="rg beta"  beta(want 300)=300  alpha(want 0)=174
```

The leak is timing-dependent: 3 of 4 runs leaked 174 entries. The 143 error appeared in every run.

On the 0.13.0 release, 3 of 3 runs leaked 520 entries with the default throttle, with no 143 error within 2.5 seconds. With `flush_throttle_ms = 0`, nothing leaked and the 143 error appeared.

### Deterministic reproduction

Stubbing `vim.fn.jobstart` and `vim.fn.jobstop` lets a test fire each job's `on_stdout`/`on_exit` callbacks in a fixed order. The leaking order is:

1. A receives 5000 lines; first paint completes and streaming starts.
2. B starts.
3. B receives 3 lines and creates its list.
4. A's `on_exit` arrives with code 143.
5. B's `on_exit` arrives with code 0.

With `flush_throttle_ms = 10` (the default), the current list ends up titled `rg alpha` and holds 3500 to 4000 `alpha` entries next to B's 3 entries. With `flush_throttle_ms = 0`, A drains before B starts, so no entries leak; the `exited with code 143` error still appears.

---

## Root cause

### Shared scheduling state

Each step below follows from the current code.

1. B's `M._exec` calls `vim.fn.jobstop` on A's job, which sends SIGTERM (exit code 143).

2. A's `on_exit` callback still runs. It calls `M._start_draining` with A's session.

3. `M._start_draining` calls `M._cancel_flush_scheduling()`, which stops B's timer, since `flush_timer` is shared.

4. `M._flush_streaming(A)` calls `setqflist({}, 'a', …)`, which appends to the current list. The current list is B's.

5. A stores its next timer in `flush_timer`. B's `M._schedule_flush` sees a timer and returns, so the two searches take turns on one timer.

6. A reaches `M._notify_completion` with exit code 143 and `stopped_by_user = false`, which reports an error.

`M._on_stdout` guards on `active_rg_job_id`, which by then holds B's job id. A's already-queued stdout callbacks pass the guard and push into A's queue.

In schedule mode (`flush_throttle_ms = 0`), `vim.schedule` returns no handle. A closure queued by a replaced search cannot be cancelled, and runs with the old session.

### Appends target the current list

`setqflist({}, 'a', …)` appends to whichever list is current. Any other command that creates or selects a quickfix list during streaming (`:vimgrep`, `:make`, `:colder`, an LSP "references" call) receives Brook's remaining results.

Reproduced on 0.13.0: a list titled `other`, created after the first paint, received 49,990 entries and was renamed `rg alpha`.

### `cancel_fn` is overwritten on validation failures

Reproduced on 0.13.0 with a stubbed `jobstart`: after `:Rg alpha` and `:Rg 'unterminated`, `:RgStop` stops nothing. In `lua/brook/init.lua`, every search entry point assigns `cancel_fn = rg.raw(…)` (or `rg.word`, `rg.selection`, `rg.repeat_last`).

`rg.raw` returns `nil` without starting a search when the command is malformed, uses `-U` or `-P`, or has no arguments. A search that is still running loses its cancel function: `:RgStop` does nothing, and the stop keymap reports "rg: no search in progress".

---

## Relevant `vim.async` behaviour

These were verified on nightly `v0.13.0-dev-1761+gd5e7c7e55c`:

- Calling a callback captured by `async.await(function(cb) … end)` resumes the task synchronously, inside the caller. The producer's push can still trigger the first paint before control returns to the event loop.

- `task:close()` closes the task's children and the closable it is suspended on (timer, or a `{ close = fn }` table). Calling a captured callback after close is a no-op, and the task body does not resume.

- An error in a top-level task that nobody observes is discarded: no message, empty `v:errmsg`.

- Closing a child task delivers `"closed"` to `pawait(child)` as a failure.

- 20,000 `async.await(1, vim.schedule)` hops took 39.4 ms; a plain `vim.schedule` chain took 6.5 ms. The difference is 1.6 µs per batch.

The first three hold on the 0.13.0 release, verified. The hop costs 1.2 to 1.7 µs more there.

Also verified on 0.13.0:

- `:raise_on_error()` reports a closed task as a `vim.schedule callback: closed` error, so every replaced search would show one. The search task uses `on_complete` and ignores `closed`.

- A `vim.system()` handle is closable, so returning it from an `await` callback is enough for `task:close()` to stop rg.

- `async.sleep()` starts its timer without refreshing libuv's cached clock, and `vim.defer_fn()` refreshes it first. Time spent on a batch therefore counts towards the pause that follows.

### Measured on 0.13.0

Medians of 9 searches over a corpus of 300 files with 200 matches each, timed until the completion notification:

- `max_results = 1000`: 11 ms on `main`, 25 ms in the prototype. The prototype notifies after its last pause.

- `max_results = 50000`: 798 ms on `main`, 548 ms in the prototype.

The gain at 50,000 comes from the shorter pauses: with `vim.uv.update_time()` called before each `async.sleep()`, the prototype takes 803 ms. Swapping `vim.system` for `jobstart` in the prototype changes nothing measurable (556 ms).

### Alternative: session-owned state without `vim.async`

Moving the job id, timer and schedule guard into the session, with a `replaced` flag, also passes the live reproduction and needs no version bump. It leaves `exec.lua` at 481 code lines, against 476 on `main` and 377 in the prototype.

The task version is preferred for the smaller code, since support for older versions can be dropped.

---

## Implementation plan

### 1. Raise the minimum version

- `README.md`: change the requirement to Neovim 0.13.0.

- `AGENTS.md`: change the stated requirement.

- `.github/workflows/test.yml`: check which Neovim version the `alpine:3.21` `neovim` package provides; switch to an image or install step that provides 0.13.

### 2. Write the regression tests first

The tests stub `vim.system`, and `main` calls `vim.fn.jobstart`. Move `main`'s producer to `vim.system` first, with the old consumer unchanged, so that the tests can run against the old behaviour.

This move has not been tried on its own. Step 3 describes the changes it needs in `M._on_stdout` and in reading stderr and the exit code.

Add `tests/rg/exec_session_test.lua` and register it in `bin/test` with `run_test 'rg/exec_session'`. `tests/rg/exec_test.lua` holds the command and parser tests.

The file stubs `vim.system` (records each call's `opts` and exit callback, and returns a fake handle whose `close` is recorded) and `vim.notify` (records messages and levels). CI needs no ripgrep.

Callbacks are fired by hand. A process stopped by SIGTERM exits with `{ code = 0, signal = 15 }` under `vim.system`, where `jobstart` gave 143.

Waits use `vim.wait` with predicates (for example "current list has 10 items"), avoiding fixed sleeps.

Cases, named with `want`/`got`:

1. Replaced search, timer mode, using the five-step order from "Deterministic reproduction": the current list has title `rg beta` and only `beta` items.

2. Replaced search, both throttle modes: A's late exit (SIGTERM) produces no notification.

3. Replaced search: A's late `on_stdout` produces no quickfix write.

4. User stop: `cancel_fn()` mid-stream, then its exit (SIGTERM); queued items still drain and the notification is `rg: stopped manually` at WARN.

5. Limit reached: `on_stdout` beyond `max_results`; the session's own handle is closed and the notification is `rg: stopped at limit (…)`.

6. Foreign list mid-stream: the test calls `setqflist({}, ' ', { title = 'other' })` during streaming; Brook's remaining items go to Brook's list and the `other` list stays empty.

7. Evicted list: the test creates 10 lists mid-stream; Brook stops writing, the process handle is closed, and no notification is shown.

8. Validation failure keeps `cancel_fn`: after `setup()`, run `:Rg alpha`, then `:Rg 'unterminated`, then `:RgStop`; the first search's handle is closed.

9. Start failure: the stub raises an error; the notification is `rg: failed to start: is ripgrep installed?` and the search task completes.

Run the file before rewriting the consumer. The behaviour behind cases 1, 2, 6 and 8 is reproduced on `main`, so they must fail; from reading the code, cases 3 and 7 fail too.

Cases 4 and 5 pass with the old consumer and pin down behaviour the rewrite keeps.

Commit the tests together with steps 3 to 6, so that CI never runs failing tests.

### 3. Rewrite the consumer as a task per search

Each search is one top-level task, named `brook.search`. It owns one child task, `brook.rg`, which waits for the rg process to exit.

The code below is the prototype's.

At the end of `M._exec`, after closing `active_task` and creating the session:

```lua
  local task = async.run('brook.search', M._run, ctx, session)
  active_task = task
  task:on_complete(function(err)
    -- A replaced search completes with this error.
    if err and err ~= 'closed' then
      error(task:traceback(tostring(err)), 0)
    end
  end)

  return function()
    session.stopped_by_user = session.proc ~= nil
    M._stop(session)
  end
```

```lua
---@async
---@param ctx brook.SearchContext
---@param session brook.ExecSession
function M._run(ctx, session)
  async.run('brook.rg', M._run_rg, ctx, session)

  while true do
    if not session.queue.is_empty() then
      local size, throttle = M._pace(ctx, session)
      if not M._update_quickfix(M._parse_batch(size, session), ctx, session) then
        M._stop(session)
        return
      end
      if throttle > 0 then
        async.sleep(throttle)
      elseif throttle == 0 then
        async.await(1, vim.schedule)
      end
    elseif session.exit_code then
      break
    else
      async.await(function(wake) session.wake = wake end)
    end
  end

  M._notify_completion(ctx, session)
end
```

`M._run_rg` awaits `vim.system`, and returns the handle so that closing the task stops rg:

```lua
---@async
function M._run_rg(ctx, session)
  local res = async.await(function(done)
    session.proc = vim.system(M._build_rg_cmd(ctx), {
      stdout = vim.schedule_wrap(function(_, data) M._on_stdout(data, ctx, session) end),
    }, vim.schedule_wrap(done))
    return session.proc
  end)
  session.stderr_lines = vim.split(res.stderr, '\n', { trimempty = true })
  session.exit_code = res.signal ~= 0 and 128 + res.signal or res.code
  session.bench.t_rg_exit = vim.uv.hrtime()
  vim.schedule(function() M._wake(session) end)
end
```

The final wake is scheduled, so that no coroutine resumes another. After `task:close()`, late callbacks are no-ops.

`vim.system()` raises an error when rg isn't in `$PATH`. `M._run_rg` catches it with `pcall`, sends the "failed to start" notification and ends the search (left out of the prototype).

`vim.fn.jobstart()` raises too (E475), so the `active_rg_job_id <= 0` branch on `main` never handles this case.

Helpers:

- `M._wake(session)`: clears `session.wake` and calls it, when set.

- `M._stop(session)`: closes `session.proc` and clears it, when set. Used by user stops, the result limit, and list eviction.

- `M._pace(ctx, session)`: returns the next batch's size and the pause after it.

```lua
--- Returns the next batch's size and the pause after it, in milliseconds. A
--- negative pause means none: the first paint fills the window in one go.
---
---@return integer size
---@return integer throttle
function M._pace(ctx, session)
  local slots = ctx.cfg.qf_open and ctx.cfg.qf_win_height - session.flushed_results or 0
  if slots > 0 then
    return slots, -1
  elseif session.exit_code then
    return ctx.cfg.drain_phase_max_batch_size, ctx.cfg.drain_phase_flush_throttle_ms
  end
  return M._with_jitter(ctx.cfg.max_batch_size, ctx.cfg.batch_jitter), ctx.cfg.flush_throttle_ms
end
```

`M._on_stdout` receives string chunks, and `nil` at the end of the output. It splits `session.stdout_buffer .. chunk` on newlines and keeps the last segment as the new buffer; at the end it enqueues what the buffer holds.

Its guard changes from `active_rg_job_id` to `session.proc`, and it calls `M._wake(session)` in place of `M._request_flush`. The limit branch calls `M._stop(session)`.

### 4. Cancellation

- Replaced by a new search: `active_task:close()`. The rg child's closable stops the job, the pending pause or wake is closed, and `M._notify_completion` is never reached.

- Stopped by the user: the function returned by `M._exec` sets `session.stopped_by_user` and calls `M._stop(session)`. rg exits, its exit callback completes the child normally, and the loop drains the queue and notifies.

- Limit reached: `M._on_stdout` sets `session.stopped_at_limit` and calls `M._stop(session)`; the rest follows the user-stop path.

- List evicted: see step 5.

User stops close the process handle directly. Closing the `brook.rg` child would deliver `"closed"` as a child failure, which the parent would have to tell apart from a real failure.

Once `M._stop` has cleared `session.proc`, `M._on_stdout` drops further output. This keeps today's behaviour, where output arriving after a stop is discarded.

### 5. Append to the search's own list by id

In `M._update_quickfix`, after the `create` call, store `session.qf_id = vim.fn.getqflist({ id = 0 }).id`. Every `append` call passes `id = session.qf_id` in the `what` table.

Verified on 0.12.5 and 0.13.0: an append with `id` set adds to that list while another list is current. Once the list has been pushed out of the 10-list history, `setqflist()` returns -1 and writes nothing.

`M._update_quickfix` returns `false` when `setqflist()` returns -1, and `true` otherwise. The task loop then stops the job and returns without notifying; the task completes once rg exits.

The resize logic (`getqflist({ winid = 0 })`) and `copen` operate on the current list and need no change.

### 6. Keep `cancel_fn` when a command fails validation

In `lua/brook/init.lua`, change each assignment to keep the previous value when the call returns `nil`:

```lua
cancel_fn = rg.raw(raw_opts, exec_cfg) or cancel_fn
```

This applies to the six call sites: `:Rg` (word and raw branches), `:RgRepeat`, and the cword, visual and repeat keymaps.

### 7. Remove the old scheduling code

- Module state: `flush_timer`, `flush_scheduled`, `active_rg_job_id`. `active_task` and `last_search_context` remain.

- Functions: `M._request_flush`, `M._schedule_flush`, `M._start_streaming`, `M._cancel_flush_scheduling`, `M._start_draining`, `M._flush_first_paint`, `M._flush_streaming`.

- `M._user_cancel_function`, replaced by the closure in `M._exec`.

- `M._on_exit` and `M._on_stderr`: their work moves into `M._run_rg` and the task loop.

- The module header comment: describe the task loop in place of the state transitions.

The `state` enum stays only if benchmark accounting needs it; otherwise the bench counters derive the phase from the remaining visible slots and `session.exit_code`.

`M._update_quickfix` (apart from step 5), `M._parse_batch`, the parsers and `M._notify_completion` stay as they are.

`docs/quickfix_optimisations.md` describes the three-phase consumer. Update the parts that refer to the removed functions or the shared timer.

---

## Behavioural differences

- Draining starts after the current pause completes, at most `flush_throttle_ms` (default 10 ms) after rg exits, and the completion notification waits for the last pause. Today `on_exit` cancels the timer and flushes immediately.

- Each batch costs 1.6 µs more in scheduling.

- A replaced search shows no notification. Today it shows `rg: exited with code 143` at ERROR.

---

## Verification

1. `./bin/test` passes on Neovim 0.13, locally and in CI.

2. Add one case to the test file: after a replacing `M._exec`, the previous task reports `completed()` once its stub exit callback has fired. This needs `active_task` exposed through a test-only accessor, following the existing `M.last_search_context()` pattern.

3. The live reproduction from "Observed behaviour", run five times, shows `alpha(want 0)=0` and no `exited with code 143` notification.

4. Manually, in a large repository: `:Rg <common word>`, then `:Rg <other word>` while the first is streaming. The quickfix list shows only the second search's results.

5. Manually: `:RgStop` mid-stream still shows the results received so far and the "stopped manually" notice.

6. Manually: `:Rg <common word>`, then `:vimgrep /x/ %` while it streams. Brook's list still receives the remaining results, and the `:vimgrep` list does not.

7. `_benchmark = true` on a large search before and after the change: `setqflist()` cumulative time within run-to-run noise, and wall time as in "Measured on 0.13.0".

---

## Out of scope

- Replacing the `cancel_fn` closures returned by `brook.rg` with a module-level `cancel()` on `brook.rg.exec`.

- The stop keymap staying silent when `cancel_fn` belongs to a finished search.

<!-- vim: set tw=0 ft=markdown: -->
