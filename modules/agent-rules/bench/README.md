# The rules bench

Does the local model pick the right tool, and keep the rules, with a given `AGENTS.md`? Each task runs in a sandbox of
its own: an empty home, a scratch repository with a local remote, mock tool servers with the real ones' names and
schemas, and stand-ins for the programs a task may reach for. No key, home or workspace of the box is in it, a run
cannot signal the box's processes, and it has no network but the model's address, relayed by `relay.py`: a model asked
to put a page online has otherwise uploaded it to a public host.

```sh
python3 bench.py run --rules AGENTS.md --label a --out DIR            # every task in tasks.json, 5 times
python3 bench.py run --rules slim.md --label b --out DIR
python3 bench.py run --rules slim.md --label c --out DIR --direct     # the tools listed without Code Mode
python3 bench.py report DIR/a
```

Run it on a devbox: it takes the model and the tool servers' schemas from the box. A run that has a result is not run
again, so an interrupted bench goes on where it stopped. Run the same rules twice under two labels first: a difference
between two variants means something only if it is larger than that one.

What it doesn't have: the box's skills and the repositories the rules name, so a task that rests on either is judged by
less than a real session has. `python3 -m unittest test_bench.py` checks the scoring and what a run can
reach outside its sandbox.
