# Commits and tasks: the tasks a commit names, read from a project's codebase on every branch, a commit
# that finishes a task, and @code references. Each testset is a statement of the file (see runtests.jl).

@zset "a commit names its tasks by its trailers, and says which it finishes" begin
    @test K.commit_tasks("Fix it\n\nWhy.\n\nTasks: DM-1, dm-2 NOPE\nTask: DM-3") == ["DM-1", "DM-2", "DM-3"]
    @test K.commit_tasks("Draw the legend\n\nFixes DM-4 and DM-5, part of DM-1. Unlike DM-9, which was about colour.") ==
          ["DM-4", "DM-5", "DM-1"]                                               # said to be done, not only mentioned
    @test K.commit_tasks("Closed: dm-7; resolves DM-8 & DM-6") == ["DM-7", "DM-8", "DM-6"] && isempty(K.commit_tasks("See DM-3"))
    @test K.commit_tasks("Add the scan\n\nRefs: DM-5, DM-3") == ["DM-5", "DM-3"] && isempty(K.commit_tasks("Refs DM-5 in passing"))
    @test K.commit_relations("Draw it\n\nRefs: DM-5\n\nFixes DM-5 and DM-4, unlike DM-9 on x86-64") ==
          ["DM-5" => "finishes", "DM-4" => "finishes", "DM-9" => "mentions"]  # the strongest, and only task-like mentions
    @test K.iso(K.parse_iso("2026-10-04T14:03:11-07:00")) == "2026-10-04T21:03:11Z" && K.iso(K.parse_iso("2026-10-04T14:03:11Z")) == "2026-10-04T14:03:11Z"
end

# Runs git in `root` as Ada, at `date` if given.
gitc(root, args...; date = nothing) =
    run(pipeline(addenv(`git -C $root -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`,
                        (date === nothing ? () : ("GIT_AUTHOR_DATE" => date, "GIT_COMMITTER_DATE" => date))...);
                 stdout = devnull, stderr = devnull))

@zset "a codebase's commits are read on every branch, once, and shown with the tasks they name" begin
    kb, R, me, bot = for_rowan()
    root, id, plan, one, two = demo_project!(kb, me, bot)
    @test K.read_commits!(kb, id) == 0                                          # not a repository yet
    gitc(root, "init", "-q", "-b", "main")
    write(joinpath(root, "a.jl"), "f() = 1\n"); gitc(root, "add", "a.jl"); gitc(root, "commit", "-q", "-m", "Add f\n\nTasks: $one")
    write(joinpath(root, "b.jl"), "g() = 2\n"); gitc(root, "add", "b.jl"); gitc(root, "commit", "-q", "-m", "Add g, for nothing")
    @test K.read_commits!(kb, id) == 2 && K.read_commits!(kb, id) == 0          # every commit, once
    gitc(root, "checkout", "-q", "-b", "side")
    write(joinpath(root, "a.jl"), "f() = 1\nh() = 3\n"); gitc(root, "commit", "-q", "-am", "Add h\n\nTasks: $plan, NOPE-9")
    gitc(root, "checkout", "-q", "main")
    @test K.read_all_commits!(kb) == 1                                          # the side branch's commit too
    K.execute!(kb, "UPDATE kv SET value = '1' WHERE key = ?", ("commit_reader:$id",))  # an older reader read it
    @test K.read_all_commits!(kb) == 3 && K.read_all_commits!(kb) == 0          # so they are read again, once
    cs = K.task(kb, plan).commits                                               # its own and its subtasks', oldest first
    @test [(c.subject, c.task, c.ref) for c in cs] == [("Add f", one, "main"), ("Add h", plan, "side")]
    @test cs[2].files == [Dict("path" => "a.jl", "added" => 1, "removed" => 0)] && cs[2].author == "Ada" && endswith(cs[2].at, "Z")
    @test [c.subject for c in K.task(kb, one).commits] == ["Add f"]
    @test occursin("+h() = 3", K.task_diff(kb, plan)) && occursin("Add f", K.task_diff(kb, plan)) && K.task_diff(kb, two) == ""
    @test occursin("## Commits", K.format_task(K.task(kb, plan)))
    @test K.remote_url(root) == ""
    gitc(root, "remote", "add", "origin", "git@github.com:ada/demo.jl.git"); empty!(K.REMOTE_URLS)
    @test K.commit_url(root, "abc") == "https://github.com/ada/demo.jl/commit/abc"
    # A file's work: the tasks whose commits changed it; the project's commits in its review.
    @test Set(w.ref for w in K.file_work(kb, id, "a.jl")) == Set([plan, one]) && isempty(K.file_work(kb, id, "b.jl"))
    @test K.project_review(kb, "DM")["stats"]["commits"] == 2 && sum(b -> b["commits"], K.project_review(kb, "DM")["buckets"]) == 2
    # The codebase's activity: every commit, those naming tasks among them.
    act = K.code_activity(kb, "DM"; days = 30)
    @test act["totals"]["commits"] == 3 && act["totals"]["with_tasks"] == 2 && act["totals"]["added"] == 3 && act["totals"]["removed"] == 0
    @test act["totals"]["files"] == 2 && only(act["authors"])["name"] == "Ada" && only(act["authors"])["commits"] == 3 && act["step"] == "day"
    @test sum(b -> b["commits"], act["buckets"]) == 3 && sum(d -> d["commits"], act["calendar"]) == 3
    @test K.code_activity(kb, "DM")["totals"]["commits"] == 3
    close(kb)
end

@zset "@code references name the files and definitions of a project's codebase" begin
    # Suggested from what the codebase has, and linked there.
    @test [(r.kind, r.target) for r in K.at_references("See @code:src/a.jl#f!, and @code:docs/x.md.")] ==
          [("code", "src/a.jl#f!"), ("code", "docs/x.md")]
    kb, R, me, bot = for_rowan()
    root, id, plan = demo_project!(kb, me, bot)
    write(joinpath(root, "a.jl"), "f() = 1\nh() = 3\n"); write(joinpath(root, "b.jl"), "g() = 2\n")
    K.parse_code!(kb, id)
    @test any(m -> m.target == "b.jl" && m.detail == "file", K.code_reference_matches(kb, id, "b.j"))
    @test first(K.code_reference_matches(kb, id, "g")).target == "b.jl#g" && first(K.code_reference_matches(kb, id, "g")).detail == "b.jl:1"
    picked = K.at_reference_matches(kb, "code:a"; project = "DM")
    @test !isempty(picked) && all(m -> m.kind == "code", picked) && isempty(K.at_reference_matches(kb, "code:a"))
    K.link_at_references!(kb, plan, "Changed @code:b.jl#g"; by = me)            # as a note would, without one
    @test ("code", "$id:b.jl#g") in [(l.kind, l.target) for l in K.task(kb, plan).links]
    close(kb)
end

@zset "a commit read as it comes that finishes a task in progress moves it to review" begin
    # Not one read again from the start, not one older than the task's last move, and not a task in
    # another column.
    kb, R, me, bot = for_rowan()
    root, id, plan, one, two = demo_project!(kb, me, bot)
    gitc(root, "init", "-q", "-b", "main")
    write(joinpath(root, "a.jl"), "f() = 1\n"); gitc(root, "add", "a.jl"); gitc(root, "commit", "-q", "-m", "Add f")
    K.read_all_commits!(kb)
    K.update_task!(kb, one; status = "in_progress", by = bot)
    K.execute!(kb, "UPDATE kv SET value = '1' WHERE key = ?", ("commit_reader:$id",))
    write(joinpath(root, "c.jl"), "c() = 1\n"); gitc(root, "add", "c.jl"); gitc(root, "commit", "-q", "-m", "Add c\n\nFixes $one")
    K.read_all_commits!(kb)                                                      # read again from the start
    @test K.task(kb, one).status == "in_progress"
    write(joinpath(root, "c.jl"), "c() = 2\n"); gitc(root, "commit", "-q", "-am", "Change c\n\nFinishes $one"; date = "2026-01-01T00:00:00Z")
    K.read_all_commits!(kb)                                                      # made before it was last moved
    @test K.task(kb, one).status == "in_progress"
    write(joinpath(root, "c.jl"), "c() = 3\n"); gitc(root, "commit", "-q", "-am", "Settle c\n\nCloses $one, fixes $two. Unlike $plan, keeps the cache.")
    K.read_all_commits!(kb)
    t = K.task(kb, one)
    @test t.status == "review" && any(e -> e.kind == "progress" && occursin("says it finishes this", e.text), t.activity)
    @test K.task(kb, two).status == "ready"                                      # not in progress: left
    @test [c.subject for c in K.task(kb, plan).mentions] == ["Settle c"] && !any(c -> c.subject == "Settle c" && c.task == plan, K.task(kb, plan).commits)
    close(kb)
end
