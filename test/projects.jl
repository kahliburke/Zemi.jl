# Projects: their keys and codebases, their boards and maps, deleting one, and what others changed.
# Each testset is a statement of the file (see runtests.jl).

@zset "a board reads only its own tasks' subtasks and the recent activity" begin
    kb = open_kb(temp_config())
    me = K.person("Rowan")
    K.create_project!(kb, "Board"; key = "BO", by = me)
    for i in 1:5
        K.create_task!(kb, "BO", "Task $i"; status = "ready", subtasks = ["a", "b"], by = me)
    end
    plan(sql, args) = [String(r.detail) for r in K.query(kb, "EXPLAIN QUERY PLAN " * sql, args)]
    board = plan(K.TASK_SELECT * " WHERE t.archived_at IS NULL AND p.key = ?", ("BO",))
    @test !any(contains("SCAN tasks"), board) && any(contains("tasks_parent"), board)
    # Each insert's id comes back from the call that made it, also with reads on other connections.
    ids = fetch.([Threads.@spawn K.create_task!(kb, "BO", "At once $i"; by = me) for i in 1:8])
    @test allunique(ids) && all(r -> K.task(kb, r).activity[1].kind == "created", ids)
    close(kb)
end

@zset "a project's map: its threads, where each stands, and what waits" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    (; Date, Day, DateTime) = K.Dates
    K.create_project!(kb, "Edge"; key = "ED", by = me)
    K.create_milestone!(kb, "ED", "Paper"; due = "2026-11-15")
    add_papers!(kb, ["2609.00001"])
    settling = K.create_task!(kb, "ED", "Settlement rates"; milestone = "Paper", status = "in_progress", by = me)
    found = K.create_task!(kb, "ED", "Count the recruits"; parent = settling, status = "done", by = me)
    expand = K.create_task!(kb, "ED", "Expand the settlement model"; parent = settling, status = "ready", by = me)
    figures = K.create_task!(kb, "ED", "Figures"; status = "review", by = me)
    K.decline_task!(kb, K.create_task!(kb, "ED", "Dropped"; status = "proposed", by = bot); by = me)
    K.note_task!(kb, found, "Cycles to period 16."; kind = "progress", by = bot)
    K.note_task!(kb, figures, "Which colour map?"; kind = "question", by = bot)
    K.link_task!(kb, settling, "paper", "2609.00001"; by = me)
    f = K.create_finding!(kb, "ED", "The model matches the counts"; evidence = [(; kind = "task", target = found)], by = bot)
    # Read as the service sends it: every task but the declined, with what they rest on and link to.
    m = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "ed"))))
    @test sort(collect(keys(m.tasks))) == sort([settling, found, expand, figures]) && m.tasks[found].parent == settling
    @test only(m.findings).ref == f && only(m.findings).tasks == [found]
    @test (settling, "paper", "2609.00001") in [(l.task, l.kind, l.target) for l in m.links]
    @test only(m.milestones).due == Date(2026, 11, 15) && only(m.milestones).start == Date(m.generated)
    # Threads: a milestone's tasks, then each task in none; or named by hand, the rest under Other.
    ts = K.threads(m)
    @test [(t.name, t.roots) for t in ts] == [("Paper", [settling]), ("No milestone", [figures])]
    @test [(t.name, t.roots) for t in K.threads(m; groups = ["Settling" => [lowercase(settling)]])] == [("Settling", [settling]), ("Other", [figures])]
    # A task in another milestone than the one above it goes to its own milestone's thread.
    K.create_milestone!(kb, "ED", "Week")
    K.update_task!(kb, expand; milestone = "Week", by = me)
    moved = K.read_project_map(kb, "ED")
    @test [(t.name, t.tasks) for t in K.threads(moved)] == [("Paper", [settling, found]), ("Week", [expand]), ("No milestone", [figures])]
    K.update_task!(kb, expand; milestone = "Paper", by = me)
    # A subtask named on its own is its thread's, and leaves the thread above it.
    @test [(t.name, t.tasks) for t in K.threads(m; groups = ["Settling" => [settling], "Escape" => [expand]])] ==
          [("Settling", [settling, found]), ("Escape", [expand]), ("Other", [figures])]
    s = K.thread_state(m, ts[1])
    @test (s.state, s.done, s.total, [x.ref for x in s.next]) == ("active", 1, 3, [settling, expand])
    s = K.thread_state(m, ts[2])
    @test [x.ref for x in s.review] == [figures] && only(s.asked).text == "Which colour map?"
    @test K.thread_state(m, ts[1]; now = m.generated + Day(20)).state == "dormant"
    @test sum(values(K.activity_by_day(m, ts[1]))) == 4                 # three made and a note
    # Planning is not work: a move between the planning columns leaves a thread as it was.
    K.update_task!(kb, expand; status = "backlog", priority = 1, by = me)
    later = K.read_project_map(kb, "ED")
    @test sum(values(K.activity_by_day(later, K.threads(later)[1]))) == 4
    table = K.glance_markdown(m, ts)
    @test occursin("| Paper | active | 1/3 |", table) && occursin("| No milestone | active | 0/1 |", table) && occursin("1 in Review, 1 question |", table)
    text = K.summary_markdown(m, ts)
    @test occursin("2 threads, 2 still open", text) && occursin("1 finding drafted: $f.", text) && occursin("Due next: Paper (15 Nov).", text)
    @test occursin("Waiting on a person: 1 in Review, 1 question from agents.", text)
    # What is finished: a done task whose parent is not, with what is under it and when it was done.
    done = only(K.finished(m))
    @test (done.ref, done.subtasks, done.commits) == (found, 0, 0) && done.at == K.done_at(m, found)
    @test occursin("**$found** Count the recruits · done", K.finished_markdown(m)) && occursin("**$f** (draft,", K.finished_markdown(m))
    # Its codebase as read: each file's size, definitions and summary.
    root = mktempdir()
    write(joinpath(root, "edge.jl"), "\"Trace a line.\"\nfunction trace(x)\n    x\nend\n\nstep(x) = x + 1\n")
    mkpath(joinpath(root, "notebooks"))
    write(joinpath(root, "notebooks", "scan.jl"), "#%% code id=run\ny = trace(1)\n")
    write(joinpath(root, "notebooks", "other.jl"), "#%% code id=run\nz = 2\n")
    code = K.add_codebase!(kb, root; name = "edge")
    K.parse_code!(kb, code)
    K.project_codebase!(kb, "ED", code; by = me)
    withcode = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "ED"))))
    @test [(f.path, f.definitions, f.work, f.used_by) for f in withcode.code] == [("edge.jl", 2, Dict{String,Int}(), ["notebooks/scan.jl"])]
    @test only(withcode.code).lines > 0
    # Its notebooks, with the files whose definitions they call and the tasks that link to them.
    K.link_task!(kb, settling, "notebook", "notebooks/scan.jl"; by = me)
    nbs = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "ED")))).notebooks
    @test sort([(n.path, n.uses, n.tasks) for n in nbs]) == [("notebooks/other.jl", String[], String[]), ("notebooks/scan.jl", ["edge.jl"], [settling])]
    # Times from git carry an offset.
    @test K.parse_iso("2026-10-05T12:00:00-07:00") == DateTime(2026, 10, 5, 19) && K.parse_iso("2026-10-05T12:00:00Z") == DateTime(2026, 10, 5, 12)
    @test K.parse_iso("2026-10-05T12:00:00+0530") == DateTime(2026, 10, 5, 6, 30) && K.parse_iso("2026-10-05T12:00:00.250Z") == DateTime(2026, 10, 5, 12)
    @test_throws "Not an ISO 8601 time" K.parse_iso("yesterday")
    @test K.iso(DateTime(2026, 10, 5, 12, 0, 9)) == "2026-10-05T12:00:09Z" && K.iso(0.9) == "1970-01-01T00:00:00Z"
    close(kb)
end

@zset "a project's key and codebase, by which an agent working in it finds it" begin
    kb, R, me, bot = for_rowan()
    root = mktempdir()
    id = K.add_codebase!(kb, root; name = "demo")
    @test K.create_project!(kb, "Demo"; key = "dm", codebase = id, by = me) == "DM"
    @test_throws ErrorException K.create_project!(kb, "Again"; key = "DM", by = me)
    @test_throws ErrorException K.create_project!(kb, "Bad"; key = "9x", by = me)
    # An agent working in the codebase's directory, or below it, finds its project.
    @test [p.key for p in K.projects(kb; path = joinpath(root, "src"))] == ["DM"] && isempty(K.projects(kb; path = tempdir()))
    # Linked to a codebase later, or unlinked, by an agent too; only to a codebase.
    K.project_codebase!(kb, "DM", id; remove = true, by = bot)
    @test isempty(K.projects(kb; path = root)) && only(K.projects(kb)).codebase == ""
    @test_throws "No codebase" K.project_codebase!(kb, "DM", "code-missing"; by = bot)
    @test_throws "No codebase" K.create_project!(kb, "Paper"; key = "PP", codebase = "2402.00785", by = me)
    K.project_codebase!(kb, "DM", id; by = bot)
    @test [p.key for p in K.projects(kb; path = root)] == ["DM"]
    @test_throws "Only a person" K.update_project!(kb, "DM"; name = "Mine", by = bot)
    close(kb)
end

@zset "deleting a project" begin
    # Other projects' links to its tasks go with it, so a project later given its key starts clean.
    kb = open_kb(temp_config(layers = Layer[]))
    me = K.Actor("Rowan", false)
    K.create_project!(kb, "Old"; key = "OLD", by = me); K.create_project!(kb, "Keep"; key = "KP", by = me)
    old = K.create_task!(kb, "OLD", "Gone"; by = me); keep = K.create_task!(kb, "KP", "Stays"; by = me)
    K.link_task!(kb, keep, "blocks", old; by = me); K.link_task!(kb, keep, "task", old; by = me)
    @test K.task(kb, old).blocked_by == [keep]
    K.delete_project!(kb, "OLD")
    K.create_project!(kb, "Old again"; key = "OLD", by = me)
    again = K.create_task!(kb, "OLD", "New"; by = me)
    @test again == old && isempty(K.task(kb, again).blocked_by) && isempty(K.task(kb, keep).links)
    close(kb)
end

@zset "what others changed on a board" begin
    kb = open_kb(temp_config())
    ada, bea = K.person("Ada"), K.person("Bea")
    helper = K.agent("Claude for Ada"; id = "Ada")
    K.create_project!(kb, "Wetlands"; key = "WE", owner = nothing, by = ada)
    mine = K.create_task!(kb, "WE", "Ada's own"; status = "ready", by = ada)
    beas = K.create_task!(kb, "WE", "Bea's"; status = "ready", by = ada)
    K.update_task!(kb, beas; title = "Bea's, retitled", by = bea)
    helped = K.create_task!(kb, "WE", "Helped"; status = "ready", by = ada)
    K.note_task!(kb, helped, "Started."; kind = "progress", by = helper)
    # For Ada: what Bea and Ada's own agent changed, not what Ada did.
    @test sort(collect(keys(K.changed_by_others(kb, "WE", "Ada")))) == sort([beas, helped])
    @test K.changed_by_others(kb, "WE", "Ada")[beas].who == "Bea" && K.changed_by_others(kb, "WE", "Ada")[helped].who == "Claude for Ada"
    @test sort(collect(keys(K.changed_by_others(kb, "WE", "Bea")))) == sort([mine, beas, helped])
    # Only within the days asked for.
    K.execute!(kb, "UPDATE task_events SET at = '2020-01-01T00:00:00Z'")
    @test isempty(K.changed_by_others(kb, "WE", "Ada"))
    close(kb)
end

@zset "renaming a person renames what they wrote" begin
    sh = shared_config(sign_up = :open, default_role = "Learner")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    ada = K.sign_in!(kb, sh, "Campus", "ada@x.org"; email = "ada@x.org", name = "alovelace", verified = true)
    K.set_roles!(kb, ada, ["Learner"])
    me, bot = K.person("alovelace"; id = "ada@x.org"), K.agent("Claude for alovelace"; id = "ada@x.org")
    try
        K.create_project!(kb, "Tides"; key = "TD", owner = ada, by = me)
        t = K.create_task!(kb, "TD", "Gauge the tides"; by = me)
        note = K.note_task!(kb, t, "Starting with the north gauge."; by = me)
        K.note_task!(kb, t, "Which gauge first?"; kind = "question", to = "anyone", by = me)
        K.note_task!(kb, t, "Read the north gauge."; kind = "progress", by = bot)
        f = K.create_finding!(kb, "TD", "Spring tides run higher"; by = me)
        K.update_finding!(kb, f; status = "accepted", by = me)
        c = K.comment_finding!(kb, f, "Checked against last year."; by = me)
        K.set_name!(kb, ada, "Ada Lovelace")
        # Everything she wrote goes by her name now, and what an agent did for her too.
        task = K.task(kb, t)
        @test task.created_by == "Ada Lovelace"
        @test [e.who for e in task.activity if e.kind in ("comment", "question", "progress")] == ["Ada Lovelace", "Ada Lovelace", "Claude for Ada Lovelace"]
        @test only(K.waiting_questions(kb; project = "TD")).asker == "Ada Lovelace"
        @test all(e.who == "Ada Lovelace" for e in K.people_events(kb, "TD", 0))
        fd = K.finding(kb, f)
        @test fd.created_by == "Ada Lovelace" && fd.status_by == "Ada Lovelace"
        @test all(a.who == "Ada Lovelace" for a in K.finding_activity(kb, f))
        @test only(K.finding_versions(kb, f)).changed_by == "Ada Lovelace"
        # A mention of her in plain text (a notification) is written with her name as it is now.
        @test K.readable_at_references(kb, "@[alovelace](person:ada@x.org) checks @[the gauge task](task:td-1), `@[x](person:ada@x.org)`") ==
              "@Ada Lovelace checks @TD-1, `@[x](person:ada@x.org)`"
        # Her notes and comments are still hers to edit, under her new name.
        renamed = K.person("Ada Lovelace"; id = "ada@x.org")
        @test K.edit_note!(kb, t, note, "Starting with the south gauge."; by = renamed) == note
        @test K.edit_finding_comment!(kb, f, c, "Checked against two years."; by = renamed) === nothing
        @test_throws "edits only its own" K.edit_note!(kb, t, note, "Not mine."; by = K.agent("Claude for Ada Lovelace"; id = "ada@x.org"))
    finally
        close(kb)
    end
end
