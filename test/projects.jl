# Projects: boards, tasks, findings, files, questions and notifications.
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

@zset "searching for the tasks a person took part in" begin
    kb = open_kb(temp_config(layers = Layer[]))
    K.add_test_account!(kb, "Benedikt Okafor"; roles = String[])
    ada_id = K.add_test_account!(kb, "Ada Byron"; roles = String[])
    ben, ada = K.person("Benedikt Okafor"), K.person("Ada Byron")
    K.create_project!(kb, "Edge"; key = "ED", owner = ada_id, by = ada)
    made = K.create_task!(kb, "ED", "Trace the currents"; by = ben)
    noted = K.create_task!(kb, "ED", "Map the spawning sites"; by = ada)
    K.note_task!(kb, noted, "The reef model is too coarse"; by = ben)
    moved = K.create_task!(kb, "ED", "Fit the growth curves"; by = ada)
    K.update_task!(kb, moved; status = "ready", by = K.agent("Claude for Benedikt Okafor"))         # their agent, for them
    given = K.create_task!(kb, "ED", "Check the reef"; by = ada)
    K.set_member!(kb, "ED", "benedikt-okafor@example.test", "contributor"; by = "ada-byron@example.test")
    K.update_task!(kb, given; assignee = "benedikt-okafor@example.test", by = ada)
    named = K.create_task!(kb, "ED", "Ask Benedikt about the reef"; by = ada)
    K.link_task!(kb, named, "person", "benedikt-okafor@example.test"; by = ada)                 # names him
    K.create_task!(kb, "ED", "Unrelated"; by = ada)
    nomeaning = (kb, t) -> Tuple{Int,String}[]
    refs(q) = Set(h.ref for h in K.search_tasks(kb, q; meaning = nomeaning))
    his = Set([made, noted, moved, given, named])
    # A name alone, its beginnings, or one letter off; a filter; a reference as the board writes it.
    @test refs("Benedict") == refs("Ben Ok") == refs("person:Benedikt") == his
    @test refs("@[Benedikt Okafor](person:benedikt-okafor@example.test)") == his
    @test refs("person:benedikt-okafor@example.test reef") == Set([noted, given, named])
    @test isempty(refs("person:Nobody")) && refs("curves") == Set([moved])
    # Each shows what the person did.
    did(ref) = only(h for h in K.search_tasks(kb, "Benedict"; meaning = nomeaning) if h.ref == ref).matches[1]
    @test did(noted).field == "person" && did(noted).snippet == "wrote: The reef model is too coarse" && did(noted).event > 0
    @test startswith(did(moved).snippet, "moved it from") && did(moved).who == "Claude for Benedikt Okafor"
    @test did(given).snippet == "assigned to it" && did(made).snippet == "created it" && did(named).snippet == "named in it"
    close(kb)
end

@zset "matching text to the tasks it is about" begin
    @test K.match_line((; field = "note", who = "Ada", kind = "comment", at = "2026-10-04T13:49:17Z", snippet = "the \x01reef\x02\nsurvey")) ==
          "Ada (comment, 2026-10-04): the **reef** survey"
    @test K.match_line((; field = "title", who = "", kind = "", at = "", snippet = "x")) == "title: x"
    kb = open_kb(temp_config(layers = Layer[]))
    me = K.person("Rowan")
    K.create_project!(kb, "Match"; key = "MT", by = me)
    build = K.create_task!(kb, "MT", "Speed up the site build"; by = me)
    K.note_task!(kb, build, "Cached the pages keyed by a hash in figure_cuts, so unchanged ones are kept"; kind = "progress", by = me)
    K.execute!(kb, "UPDATE tasks SET archived_at = '2026-10-01' WHERE id = ?", (K.task_id_or_nothing(kb, build),))   # finished and archived
    phone = K.create_task!(kb, "MT", "Add a gallery for the hydrophone images"; by = me)
    transect = K.create_task!(kb, "MT", "Add a gallery for the transect drawings"; by = me)
    gone = K.create_task!(kb, "MT", "Hydrophone gallery, as first asked"; by = me)
    K.execute!(kb, "UPDATE tasks SET declined_at = '2026-10-02' WHERE id = ?", (K.task_id_or_nothing(kb, gone),))
    for i in 1:30
        K.create_task!(kb, "MT", "Other work number $i on the site and its pages"; by = me)
    end
    refs(m) = [t.ref for t in m.tasks]
    @test K.match_terms("Where is the hydrophone gallery, and what did QC do in 3D?") == ["hydrophone", "gallery", "qc", "3d"]
    # A sentence naming an identifier finds the archived task whose note alone names it, by words alone.
    one = only(K.match_tasks(kb, [(; id = "a", text = "We should reuse the figure_cuts hash when a build makes the pages again")]))
    @test one.id == "a" && build in first(refs(one), 3)
    hit = only(t for t in one.tasks if t.ref == build)
    @test hit.archived && any(x -> x.field == "note" && x.kind == "progress" && occursin("\x01figure\x02", x.snippet), hit.matches)
    @test !(build in refs(only(K.match_tasks(kb, [(; id = "a", text = "the figure_cuts hash")]; archived = false))))
    # The task naming the subject ranks above one of the same kind; a declined one never shows.
    two = only(K.match_tasks(kb, [(; id = "b", text = "Where is the gallery for the hydrophone images going?")]))
    @test first(refs(two)) == phone && findfirst(==(transect), refs(two)) > 1 && !(gone in refs(two))
    @test !(phone in refs(only(K.match_tasks(kb, [(; id = "b", text = "hydrophone gallery")]; visible = r -> r != phone))))
    @test isempty(only(K.match_tasks(kb, [(; id = "c", text = "the and of it")])).tasks)
    # Many at once, by words alone, quickly; with meaning, every text embedded in one request.
    items = [(; id = string(i), text = "The hydrophone gallery and the transect drawings, item $i") for i in 1:25]
    t = @elapsed out = K.match_tasks(kb, items)
    @test length(out) == 25 && all(m -> !isempty(m.tasks), out) && t < 5
    asked = Ref(0)
    rankings(kb, texts) = (asked[] += 1; [[(K.task_id_or_nothing(kb, transect), "t:$(K.task_id_or_nothing(kb, transect))")] for _ in texts])
    fused = K.match_tasks(kb, items[1:3]; meaning = true, rankings)
    @test asked[] == 1 && all(m -> transect in refs(m), fused)
    # Where several tasks stand, in one call.
    st = K.task_statuses(kb, [build, phone, "MT-999"])
    @test [x.ref for x in st] == [build, phone] && st[1].archived && !isempty(st[1].last_note_at) && st[2].last_note_at == ""
    close(kb)
end

@zset "a task or project asked for twice" begin
    kb = open_kb(temp_config())
    me, ada = K.person("Rowan"), K.person("Ada")
    @test K.create_project!(kb, "Twice"; key = "TW", by = me) == "TW"
    @test K.create_project!(kb, "Twice"; key = "tw", by = me) == "TW"                    # the same, moments later: that one
    @test_throws "already" K.create_project!(kb, "Other"; key = "TW", by = me)
    @test_throws "already" K.create_project!(kb, "Twice"; key = "TW", by = ada)
    made = K.create_task!(kb, "TW", "Write it"; subtasks = ["One"], by = me)
    @test K.create_task!(kb, "TW", "Write it"; subtasks = ["One"], by = me) == made
    @test K.scalar(kb, "SELECT count(*) FROM tasks") == 2                                 # the task and its subtask, once
    @test K.create_task!(kb, "TW", "Write it"; by = ada) != made                         # someone else's
    @test K.create_task!(kb, "TW", "Write it"; body = "More", by = me) != made           # another task
    @test K.create_task!(kb, "TW", "One"; parent = made, by = me) == "TW-2"              # the plan's subtask, asked for again
    # Asked for again later, it is another task.
    K.execute!(kb, "UPDATE tasks SET created_at = '2020-01-01T00:00:00Z'")
    @test K.create_task!(kb, "TW", "Write it"; by = me) != made
    close(kb)
end

@zset "projects and tasks" begin
    kb = open_kb(temp_config())
    # Run for one person, Rowan: their account, which work and questions go to.
    R = K.owner(kb).email
    me, bot = K.person("Rowan"; id = R), K.agent("Claude for Rowan"; id = R)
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
    K.create_milestone!(kb, "DM", "First"; due = "2026-11-01")
    @test_throws ErrorException K.create_milestone!(kb, "DM", "Bad date"; due = "soon")
    # Changed after it is made: its date, description and name; what is not given stays.
    K.create_project!(kb, "Milestones"; key = "ME", by = me)
    K.create_milestone!(kb, "ME", "Kept")
    K.create_milestone!(kb, "ME", "Later"; description = "After the first.")
    @test K.update_milestone!(kb, "ME", "Later"; due = "2026-12-01") == "Later"
    @test K.update_milestone!(kb, "ME", "Later"; rename = "Second pass") == "Second pass"
    m = only(filter(x -> x.name == "Second pass", K.milestones(kb, "ME")))
    @test (m.due, m.description) == ("2026-12-01", "After the first.")
    K.update_milestone!(kb, "ME", "Second pass"; due = "")
    @test only(filter(x -> x.name == "Second pass", K.milestones(kb, "ME"))).due == ""
    @test_throws "already has a milestone Kept" K.update_milestone!(kb, "ME", "Second pass"; rename = "Kept")
    @test_throws "YYYY-MM-DD" K.update_milestone!(kb, "ME", "Second pass"; due = "soon")
    @test_throws "No milestone Nowhere" K.update_milestone!(kb, "ME", "Nowhere"; due = "2026-12-01")
    K.update_milestone!(kb, "ME", "Second pass"; start = "2026-11-15")
    @test only(filter(x -> x.name == "Second pass", K.milestones(kb, "ME"))).start == "2026-11-15"
    K.update_milestone!(kb, "ME", "Second pass"; rename = "Later")

    # An agent's plan, with its subtasks, waits in Proposed; only a person moves it on, and they go with it.
    ref = K.create_task!(kb, "DM", "Plan the work"; body = "1. a\n2. b", milestone = "First", subtasks = ["Step one", "Step two"], status = "ready", by = bot)
    @test ref == "DM-1" && all(t -> t.status == "proposed", K.tasks(kb; project = "DM"))
    @test_throws ErrorException K.update_task!(kb, ref; status = "in_progress", by = bot)
    K.update_task!(kb, "dm-1"; status = "ready", by = me)
    @test [(t.ref, t.status) for t in K.tasks(kb; project = "DM")] == [("DM-1", "ready"), ("DM-2", "ready"), ("DM-3", "ready")]
    K.update_task!(kb, "DM-1"; status = "in_progress", by = bot)                # approved: the agent moves it along
    @test_throws ErrorException K.update_task!(kb, "DM-1"; status = "proposed", by = bot)
    # Commits against tasks: read from the linked codebase's repository on every branch, by their trailers.
    @test K.commit_tasks("Fix it\n\nWhy.\n\nTasks: DM-1, dm-2 NOPE\nTask: DM-3") == ["DM-1", "DM-2", "DM-3"]
    @test K.commit_tasks("Draw the legend\n\nFixes DM-4 and DM-5, part of DM-1. Unlike DM-9, which was about colour.") ==
          ["DM-4", "DM-5", "DM-1"]                                               # said to be done, not only mentioned
    @test K.commit_tasks("Closed: dm-7; resolves DM-8 & DM-6") == ["DM-7", "DM-8", "DM-6"] && isempty(K.commit_tasks("See DM-3"))
    @test K.commit_tasks("Add the scan\n\nRefs: DM-5, DM-3") == ["DM-5", "DM-3"] && isempty(K.commit_tasks("Refs DM-5 in passing"))
    @test K.commit_relations("Draw it\n\nRefs: DM-5\n\nFixes DM-5 and DM-4, unlike DM-9 on x86-64") ==
          ["DM-5" => "finishes", "DM-4" => "finishes", "DM-9" => "mentions"]  # the strongest, and only task-like mentions
    @test K.iso(K.parse_iso("2026-10-04T14:03:11-07:00")) == "2026-10-04T21:03:11Z" && K.iso(K.parse_iso("2026-10-04T14:03:11Z")) == "2026-10-04T14:03:11Z"
    @test K.read_commits!(kb, id) == 0                                          # not a repository yet
    gitc(args...) = run(pipeline(`git -C $root -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`; stdout = devnull, stderr = devnull))
    gitc("init", "-q", "-b", "main")
    write(joinpath(root, "a.jl"), "f() = 1\n"); gitc("add", "a.jl"); gitc("commit", "-q", "-m", "Add f\n\nTasks: DM-2")
    write(joinpath(root, "b.jl"), "g() = 2\n"); gitc("add", "b.jl"); gitc("commit", "-q", "-m", "Add g, for nothing")
    @test K.read_commits!(kb, id) == 2 && K.read_commits!(kb, id) == 0          # every commit, once
    gitc("checkout", "-q", "-b", "side")
    write(joinpath(root, "a.jl"), "f() = 1\nh() = 3\n"); gitc("commit", "-q", "-am", "Add h\n\nTasks: DM-1, NOPE-9")
    gitc("checkout", "-q", "main")
    @test K.read_all_commits!(kb) == 1                                          # the side branch's commit too
    K.execute!(kb, "UPDATE kv SET value = '1' WHERE key = ?", ("commit_reader:$id",))  # an older reader read it
    @test K.read_all_commits!(kb) == 3 && K.read_all_commits!(kb) == 0          # so they are read again, once
    cs = K.task(kb, "DM-1").commits                                             # its own and its subtasks', oldest first
    @test [(c.subject, c.task, c.ref) for c in cs] == [("Add f", "DM-2", "main"), ("Add h", "DM-1", "side")]
    @test cs[2].files == [Dict("path" => "a.jl", "added" => 1, "removed" => 0)] && cs[2].author == "Ada" && endswith(cs[2].at, "Z")
    @test [c.subject for c in K.task(kb, "DM-2").commits] == ["Add f"]
    @test occursin("+h() = 3", K.task_diff(kb, "DM-1")) && occursin("Add f", K.task_diff(kb, "DM-1")) && K.task_diff(kb, "DM-3") == ""
    @test occursin("## Commits", K.format_task(K.task(kb, "DM-1")))
    @test K.remote_url(root) == ""
    gitc("remote", "add", "origin", "git@github.com:ada/demo.jl.git"); empty!(K.REMOTE_URLS)
    @test K.commit_url(root, "abc") == "https://github.com/ada/demo.jl/commit/abc"
    # A file's work: the tasks whose commits changed it; the project's commits in its review.
    @test Set(w.ref for w in K.file_work(kb, id, "a.jl")) == Set(["DM-1", "DM-2"]) && isempty(K.file_work(kb, id, "b.jl"))
    @test K.project_review(kb, "DM")["stats"]["commits"] == 2 && sum(b -> b["commits"], K.project_review(kb, "DM")["buckets"]) == 2
    # The codebase's activity: every commit, those naming tasks among them.
    act = K.code_activity(kb, "DM"; days = 30)
    @test act["totals"]["commits"] == 3 && act["totals"]["with_tasks"] == 2 && act["totals"]["added"] == 3 && act["totals"]["removed"] == 0
    @test act["totals"]["files"] == 2 && only(act["authors"])["name"] == "Ada" && only(act["authors"])["commits"] == 3 && act["step"] == "day"
    @test sum(b -> b["commits"], act["buckets"]) == 3 && sum(d -> d["commits"], act["calendar"]) == 3
    @test K.code_activity(kb, "DM")["totals"]["commits"] == 3
    # @code references: files and definitions of the project's codebase, suggested and linked there.
    @test [(r.kind, r.target) for r in K.at_references("See @code:src/a.jl#f!, and @code:docs/x.md.")] ==
          [("code", "src/a.jl#f!"), ("code", "docs/x.md")]
    K.parse_code!(kb, id)
    @test any(m -> m.target == "b.jl" && m.detail == "file", K.code_reference_matches(kb, id, "b.j"))
    @test first(K.code_reference_matches(kb, id, "g")).target == "b.jl#g" && first(K.code_reference_matches(kb, id, "g")).detail == "b.jl:1"
    picked = K.at_reference_matches(kb, "code:a"; project = "DM")
    @test !isempty(picked) && all(m -> m.kind == "code", picked) && isempty(K.at_reference_matches(kb, "code:a"))
    K.link_at_references!(kb, "DM-1", "Changed @code:b.jl#g"; by = me)            # as a note would, without one
    @test ("code", "$id:b.jl#g") in [(l.kind, l.target) for l in K.task(kb, "DM-1").links]
    # A commit read as it comes that finishes a task in progress moves it to review; not one read again
    # from the start, not one older than the task's last move, and not a task in another column.
    K.update_task!(kb, "DM-2"; status = "in_progress", by = bot)
    gitd(date, args...) = run(pipeline(addenv(`git -C $root -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`,
                                              "GIT_AUTHOR_DATE" => date, "GIT_COMMITTER_DATE" => date); stdout = devnull, stderr = devnull))
    K.execute!(kb, "UPDATE kv SET value = '1' WHERE key = ?", ("commit_reader:$id",))
    write(joinpath(root, "c.jl"), "c() = 1\n"); gitc("add", "c.jl"); gitc("commit", "-q", "-m", "Add c\n\nFixes DM-2")
    K.read_all_commits!(kb)                                                      # read again from the start
    @test K.task(kb, "DM-2").status == "in_progress"
    write(joinpath(root, "c.jl"), "c() = 2\n"); gitd("2026-01-01T00:00:00Z", "commit", "-q", "-am", "Change c\n\nFinishes DM-2")
    K.read_all_commits!(kb)                                                      # made before DM-2 was last moved
    @test K.task(kb, "DM-2").status == "in_progress"
    write(joinpath(root, "c.jl"), "c() = 3\n"); gitc("commit", "-q", "-am", "Settle c\n\nCloses DM-2, fixes DM-3. Unlike DM-1, keeps the cache.")
    K.read_all_commits!(kb)
    t2 = K.task(kb, "DM-2")
    @test t2.status == "review" && any(e -> e.kind == "progress" && occursin("says it finishes this", e.text), t2.activity)
    @test K.task(kb, "DM-3").status == "ready"                                  # not in progress: left
    @test [c.subject for c in K.task(kb, "DM-1").mentions] == ["Settle c"] && !any(c -> c.subject == "Settle c" && c.task == "DM-1", K.task(kb, "DM-1").commits)
    # A person's task starts where they put it; ordering within a column; blocking; notes and links.
    K.create_task!(kb, "DM", "Read the papers"; by = me)
    K.create_task!(kb, "DM", "Write it up"; by = me)
    K.update_task!(kb, "DM-5"; before = "DM-4", by = me)
    @test [t.ref for t in K.tasks(kb; project = "DM", status = "backlog", top = true)] == ["DM-5", "DM-4"]
    K.update_task!(kb, "DM-4"; blocked = "Waiting for the PDFs", by = me)
    K.link_task!(kb, "DM-2", "blocks", "dm-1"; by = bot)
    K.link_task!(kb, "DM-1", "paper", "2402.00785"; by = bot)
    @test_throws K.Refusal K.link_task!(kb, "DM-1", "task", "DM-99"; by = bot)
    K.note_task!(kb, "DM-1", "Started on step one"; kind = "progress", by = bot)
    K.update_task!(kb, "DM-2"; status = "done", by = bot)
    t = K.task(kb, "DM-1")
    @test t.status == "in_progress" && (t.subtasks, t.subtasks_done) == (2, 1) && t.blocked_by == ["DM-2"] && t.milestone == "First"
    @test [(a.who, a.kind) for a in t.activity] == [("Claude for Rowan", "created"), ("Rowan", "status"), ("Rowan", "edit"),   # approved: given to the agents
                                                   ("Claude for Rowan", "status"), ("Claude for Rowan", "link"), ("Claude for Rowan", "progress")]
    @test K.task(kb, "DM-4").blocked == "Waiting for the PDFs"
    @test Base.structdiff(only(K.milestones(kb, "DM")), (; created_at = "")) ==
          (; name = "First", description = "", start = "", due = "2026-11-01", closed = false, closed_at = "", done = 0, total = 1, active = false)
    @test [p.open for p in K.projects(kb) if p.key == "DM"] == [3]                 # subtasks are not counted
    # Approving a plan approves the tasks under it at every depth.
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    top = K.create_task!(kb, "NE", "Top"; subtasks = ["Middle"], by = bot)                   # NE-1, with NE-2
    deep = K.create_task!(kb, "NE", "Bottom"; parent = "NE-2", by = bot)                     # NE-3, under NE-2
    K.update_task!(kb, top; status = "ready", by = me)
    @test K.task(kb, "NE-2").status == "ready" && K.task(kb, deep).status == "ready"
    # Moving tasks into and out of other tasks; never under one of their own.
    K.update_task!(kb, deep; parent = "", by = me)
    @test K.task(kb, deep).parent == "" && K.task(kb, "NE-2").subtasks == 0
    K.update_task!(kb, deep; parent = "NE-1", by = me)
    @test K.task(kb, deep).parent == "NE-1" && K.task(kb, "NE-1").subtasks == 2
    @test_throws ErrorException K.update_task!(kb, "NE-1"; parent = "NE-2", by = me)          # NE-2 is part of NE-1
    @test_throws ErrorException K.update_task!(kb, "NE-1"; parent = "DM-1", by = me)          # another project
    # A person's task is theirs; its subtasks assigned to an agent are the agent's to take.
    K.update_task!(kb, "NE-1"; status = "in_progress", assignee = "Rowan", by = me)
    K.update_task!(kb, "NE-2"; status = "ready", assignee = "Rowan", by = me)
    K.update_task!(kb, deep; status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    @test K.next_task(kb, "NE") == deep
    # What waits on a person: whole plans to approve once, a subtask proposed under an approved task,
    # tasks in Review, and their own open tasks.
    K.create_task!(kb, "NE", "Proposed under an approved task"; parent = "NE-1", by = bot)          # NE-4
    K.update_task!(kb, "NE-2"; status = "review", by = me)
    w = K.waiting(kb; me = R)
    @test "NE-4" in [t.ref for t in w.proposed] && !any(t -> t.parent == "DM-6", w.proposed)       # DM-6's subtasks come with it
    @test [t.ref for t in w.review] == ["NE-2"] && [t.ref for t in w.mine] == ["NE-1", "NE-2"]
    @test isempty(K.waiting(kb).mine)
    # An agent's question goes to the task's assignee and waits on them until they reply to it: a
    # comment that is not a reply, or an agent's progress, answers nothing.
    q1 = K.note_task!(kb, "NE-1", "Should the bottom task stay under NE-1?"; kind = "question", by = bot)
    asked_of(who) = [(t.ref, t.question, t.asker) for t in K.waiting(kb; me = who).questions]
    @test asked_of(R) == [("NE-1", "Should the bottom task stay under NE-1?", "Claude for Rowan")]
    @test isempty(asked_of("Bea")) && isempty(K.waiting(kb).questions)
    progress = K.note_task!(kb, "NE-1", "Still checking"; kind = "progress", by = bot)
    K.note_task!(kb, "NE-1", "Looking at it."; by = me)
    @test length(asked_of(R)) == 1
    @test_throws "a reply is to a question" K.note_task!(kb, "NE-1", "Seen"; by = me, reply_to = progress)
    @test_throws "A reply is a comment" K.note_task!(kb, "NE-1", "Done"; kind = "progress", by = bot, reply_to = q1)
    @test_throws "Only a question" K.note_task!(kb, "NE-1", "Hello"; by = me, to = "agents")
    K.note_task!(kb, "NE-1", "Yes, keep it there."; by = me, reply_to = q1)
    @test isempty(asked_of(R))
    # An agent waiting for people (task_wait) is told what answers its question.
    @test occursin("Rowan answered note $q1: Yes, keep it there.", K.people_events_text(K.people_events(kb, "NE", q1)))
    @test occursin("asked Rowan (answered): Should", K.format_task(K.task(kb, "NE-1")))
    @test_throws ErrorException K.note_task!(kb, "NE-1", "?"; kind = "shout", by = bot)
    # A question asked back goes to whoever asked the first, which waits on its answer meanwhile.
    q2 = K.note_task!(kb, "NE-1", "Shall I split it?"; kind = "question", by = bot)
    back = K.note_task!(kb, "NE-1", "Split how?"; kind = "question", by = me, reply_to = q2)
    @test isempty(asked_of(R))
    a = K.asked_of_agents(kb, "NE")
    @test [(t.ref, t.question, t.note) for t in a] == [("NE-1", "Split how?", back)]
    @test occursin("Rowan asked [note $back]: Split how?", K.questions_text(a))
    states() = Dict(e.id => e.state for e in K.task(kb, "NE-1").activity if e.kind == "question")
    @test states()[q2] == "asked back" && states()[back] == "open"
    K.note_task!(kb, "NE-1", "In two, by phase."; by = bot, reply_to = back)
    @test isempty(K.asked_of_agents(kb, "NE")) && asked_of(R) == [("NE-1", "Shall I split it?", "Claude for Rowan")]
    @test states()[q2] == "open" && states()[back] == "answered"
    K.note_task!(kb, "NE-1", "Yes, split it."; by = me, reply_to = q2)
    @test isempty(asked_of(R)) && states()[q2] == "answered"
    # A person's question goes to the agents, shown before the next task, until an agent replies to it.
    w1 = K.note_task!(kb, "NE-2", "Why is this in Review?"; kind = "question", by = me)
    a = K.asked_of_agents(kb, "NE")
    @test [(t.ref, t.question, t.asker) for t in a] == [("NE-2", "Why is this in Review?", "Rowan")]
    @test isempty(asked_of(R)) && isempty(K.asked_of_agents(kb, "DM"))
    @test occursin("asked the agents (waiting for an agent's reply): Why", K.format_task(K.task(kb, "NE-2")))
    @test_throws "Ask someone else" K.note_task!(kb, "NE-2", "Me?"; kind = "question", by = me, to = "Rowan")
    K.note_task!(kb, "NE-2", "Its subtasks are done."; by = bot)                                  # not a reply
    @test length(K.asked_of_agents(kb, "NE")) == 1
    K.note_task!(kb, "NE-2", "Its subtasks are done."; by = bot, reply_to = w1)
    @test isempty(K.asked_of_agents(kb, "NE"))
    # The answer waits on whoever asked until they write on the task again or mark it resolved.
    answered() = [(t.ref, t.question, t.answer, t.answerer) for t in K.waiting(kb; me = R).answered]
    @test answered() == [("NE-2", "Why is this in Review?", "Its subtasks are done.", "Claude for Rowan")]
    @test isempty(K.waiting(kb; me = "Ada").answered) && isempty(K.waiting(kb).answered)
    w2 = K.note_task!(kb, "NE-2", "Which ones?"; kind = "question", by = me)
    @test isempty(answered()) && any(t -> t.ref == "NE-2", K.asked_of_agents(kb, "NE"))
    K.note_task!(kb, "NE-2", "All three."; by = bot, reply_to = w2)
    @test answered() == [("NE-2", "Which ones?", "All three.", "Claude for Rowan")]
    K.resolve_question!(kb, "NE-2", w2; by = me)
    @test isempty(answered())
    @test_throws "No open question" K.resolve_question!(kb, "NE-2", w2; by = me)
    # A question with no one assigned goes to anyone; resolved, or on a task that is done, it waits no
    # more. An agent resolves only its own.
    qt = K.create_task!(kb, "NE", "Ask about it"; status = "ready", by = me)
    mesh = K.note_task!(kb, qt, "Which mesh?"; kind = "question", by = bot)
    asking() = [t.ref for t in K.waiting(kb).questions]
    @test qt in asking() && qt in [t.ref for t in K.waiting(kb; me = "Bea").questions]
    # It waits on the person the agent works for too (run for one person, the only one there is),
    # as a question to answer rather than one they asked.
    rowan = K.waiting(kb; me = R)
    @test qt in [t.ref for t in rowan.questions] && !(qt in [t.ref for t in rowan.asked])
    @test_throws "only its own" K.resolve_question!(kb, qt, mesh; by = K.agent("Claude for Bea"))
    K.resolve_question!(kb, qt, mesh; by = me)
    @test !(qt in asking())
    K.note_task!(kb, qt, "And the boundary?"; kind = "question", by = bot)
    @test qt in asking()
    K.update_task!(kb, qt; status = "done", by = me)
    @test !(qt in asking())
    K.delete_task!(kb, qt; by = me)
    @test occursin("asked the agents (resolved): Which ones?", K.format_task(K.task(kb, "NE-2")))
    # @-references: read from the prose (not code), each once, and shown to agents plainly.
    text = "See @NE-1 and @arXiv:2402.00785, with @[Dana Iles](author:iles|d), `@NE-2` and @NE-1 again."
    @test [(r.kind, r.target, r.label) for r in K.at_references(text)] ==
          [("task", "NE-1", "NE-1"), ("paper", "2402.00785", "2402.00785"), ("author", "iles|d", "Dana Iles")]
    @test isempty(K.at_references("mail me@NE-1.org, or see ```\n@NE-1\n```"))
    # An uploaded paper, short or labelled.
    @test [(r.kind, r.target) for r in K.at_references("From @doc-5f13926ae1, and @[Tori](paper:doc-0123456789).")] ==
          [("paper", "doc-5f13926ae1"), ("paper", "doc-0123456789")]
    @test K.plain_at_references("@[Tori](paper:doc-0123456789)") == "@doc-0123456789 (Tori)"
    @test K.plain_at_references("ask @[Rowan](person:rowan@x.org) about @[NE-1](task:NE-1), not `@[x](task:NE-9)`") ==
          "ask @Rowan (person rowan@x.org) about @NE-1, not `@[x](task:NE-9)`"
    # Each becomes a link of the task, once: not a task that does not exist, nor the task itself.
    K.note_task!(kb, "NE-2", "Builds on @NE-1, see @arXiv:2402.00785; not @NE-999 or @NE-2."; by = me)
    linked() = [(l.kind, l.target) for l in K.task(kb, "NE-2").links]
    @test ("task", "NE-1") in linked() && ("paper", "2402.00785") in linked() && !any(l -> l[2] in ("NE-999", "NE-2"), linked())
    n = length(linked())
    K.note_task!(kb, "NE-2", "Again @NE-1"; by = bot)
    @test length(linked()) == n
    made = K.create_task!(kb, "NE", "Follows @NE-1"; body = "Ask @[Rowan](person:Rowan).", by = me)
    @test Set((l.kind, l.target, l.label) for l in K.task(kb, made).links) == Set([("task", "NE-1", ""), ("person", "Rowan", "")])
    # Editing a note: its author, or a person for an agent's; the earlier text kept, links and search following.
    note = K.note_task!(kb, "NE-2", "Checked the stochastic runs"; kind = "progress", by = bot)
    K.execute!(kb, "UPDATE task_events SET at = ? WHERE id = ?", ("2026-01-07T23:55:04Z", note))
    @test K.edit_note!(kb, "NE-2", note, "Checked the deterministic runs against @arXiv:2501.00001"; by = bot) == note
    edited = only(e for e in K.task(kb, "NE-2").activity if e.id == note)
    @test edited.text == "Checked the deterministic runs against @arXiv:2501.00001" && !isempty(edited.edited_at) && edited.kind == "progress"
    @test [h.text for h in K.note_history(kb, note)] == ["Checked the stochastic runs"] && only(K.note_history(kb, note)).who == bot.name
    @test ("paper", "2501.00001") in linked()
    nomeaning(kb, text) = Tuple{Int,String}[]
    @test any(t -> t.ref == "NE-2", K.search_tasks(kb, "deterministic"; meaning = nomeaning)) &&
          !any(t -> t.ref == "NE-2", K.search_tasks(kb, "stochastic"; meaning = nomeaning))
    K.edit_note!(kb, "NE-2", note, "Checked the deterministic runs"; by = me, maintainer = true)   # a maintainer corrects any agent's
    @test length(K.note_history(kb, note)) == 2
    # A person corrects the notes of agents working for them; another's, only as a maintainer.
    rowans = K.note_task!(kb, "NE-2", "Ran the deterministic case"; kind = "progress", by = K.agent("Claude for Rowan"; id = R))
    @test K.edit_note!(kb, "NE-2", rowans, "Ran the deterministic case twice"; by = me) == rowans
    @test_throws "agents working for them" K.edit_note!(kb, "NE-2", rowans, "Changed"; by = K.person("Bea"))
    beas = K.note_task!(kb, "NE-2", "Bea's agent's progress"; kind = "progress", by = K.agent("Claude for Bea"; id = "bea@x.org"))
    @test_throws "agents working for them" K.edit_note!(kb, "NE-2", beas, "Changed"; by = me)
    @test K.edit_note!(kb, "NE-2", rowans, "Ran the deterministic case, twice"; by = K.person("Bea"), maintainer = true) == rowans
    latest_edit = last(K.note_history(kb, note)).at
    @test occursin("$(edited.at) $(edited.who) (agent) [note $note, edited $latest_edit]: reported: Checked the deterministic runs", K.format_task(K.task(kb, "NE-2")))
    mine = K.note_task!(kb, "NE-2", "My own words"; by = me)
    @test_throws "An agent edits only its own" K.edit_note!(kb, "NE-2", mine, "Changed"; by = bot)
    @test_throws "their own notes" K.edit_note!(kb, "NE-2", mine, "Changed"; by = K.person("Bea"))
    @test_throws "A note needs text" K.edit_note!(kb, "NE-2", mine, "  "; by = me)
    @test_throws "No note" K.edit_note!(kb, "NE-1", mine, "Elsewhere"; by = me)
    status = first(e.id for e in K.task(kb, "NE-2").activity if e.kind == "status")
    @test_throws "Only comments" K.edit_note!(kb, "NE-2", status, "Moved"; by = me)
    # Removing a note: by whoever may edit it; it goes from the activity and search, its replies stay,
    # and the activity keeps that it was removed.
    asked = K.note_task!(kb, "NE-2", "Which seed did the stochastic runs use?"; kind = "question", by = me)
    reply = K.note_task!(kb, "NE-2", "Seed 7."; kind = "comment", reply_to = asked, by = bot)
    @test_throws "An agent removes only its own" K.remove_note!(kb, "NE-2", asked; by = bot)
    @test_throws "their own notes" K.remove_note!(kb, "NE-2", asked; by = K.person("Bea"))
    @test_throws "Only comments" K.remove_note!(kb, "NE-2", status; by = me)
    K.remove_note!(kb, "NE-2", asked; by = me)
    act = K.task(kb, "NE-2").activity
    @test !any(e -> e.id == asked, act) && any(e -> e.id == reply, act) && last(act).kind == "removed" && last(act).detail["kind"] == "question"
    @test occursin("removed a question (note $asked)", K.format_task(K.task(kb, "NE-2")))
    @test !any(t -> t.ref == "NE-2", K.search_tasks(kb, "seed did"; meaning = nomeaning))
    @test_throws "No note" K.remove_note!(kb, "NE-2", asked; by = me)
    # An edited question stays the question it was.
    asked = K.note_task!(kb, "NE-2", "Which runs?"; kind = "question", by = bot)
    K.edit_note!(kb, "NE-2", asked, "Which runs, deterministic or stochastic?"; by = bot)
    @test only(e for e in K.task(kb, "NE-2").activity if e.id == asked).kind == "question"
    K.note_task!(kb, "NE-2", "Deterministic."; by = me)
    @test !any(e -> e.kind == "link", K.task(kb, made).activity)                 # the text shows them
    K.update_task!(kb, made; body = "Read @[Dana Iles](author:iles|d).", by = me)
    @test ("author", "iles|d", "Dana Iles") in [(l.kind, l.target, l.label) for l in K.task(kb, made).links]
    @test occursin("Read @Dana Iles (author iles|d).", K.format_task(K.task(kb, made)))
    # What the picker offers for what is typed.
    @test ("task", "NE-1") in [(m.kind, m.target) for m in K.at_reference_matches(kb, "ne-1")]
    @test all(m -> m.kind in K.AT_REFERENCE_KINDS, K.at_reference_matches(kb, ""))
    K.delete_task!(kb, made; by = me)
    # Deleting a task takes its subtasks, their links and other tasks' links to them; numbers are not reused.
    gone = K.create_task!(kb, "NE", "Short-lived"; parent = "NE-1", subtasks = ["Under it"], by = me)
    K.link_task!(kb, "NE-2", "blocks", K.task(kb, gone).subtasks_list[1].ref; by = me)
    K.link_task!(kb, gone, "paper", "2402.00785"; by = me)
    @test K.delete_task!(kb, gone; by = me) == 2
    @test_throws K.Refusal K.task(kb, gone)
    @test !any(l -> l.kind == "blocks", K.task(kb, "NE-2").links)
    @test K.task(kb, "NE-1").activity[end].kind == "deleted" && K.task(kb, "NE-1").activity[end].text == gone
    @test K.create_task!(kb, "NE", "After"; by = me) != gone
    # Done tasks leave the board for the archive, with their subtasks, and can come back.
    arch = K.create_task!(kb, "NE", "Finished"; status = "done", subtasks = ["Its part"], by = me)
    @test_throws ErrorException K.archive_task!(kb, "NE-2"; by = me)                            # not done
    @test K.archive_done!(kb, "NE"; by = me) == 1
    @test !any(t -> t.ref == arch, K.tasks(kb; project = "NE", limit = 1000)) && K.next_task(kb, "NE") !== arch
    @test [t.ref for t in K.tasks(kb; project = "NE", archived = true, top = true)] == [arch]
    @test !isempty(K.task(kb, arch).archived_at) && !isempty(K.task(kb, K.task(kb, arch).subtasks_list[1].ref).archived_at)
    K.archive_task!(kb, arch; undo = true, by = me)
    @test isempty(K.task(kb, arch).archived_at) && any(t -> t.ref == arch, K.tasks(kb; project = "NE", status = "done"))
    @test [e.kind for e in K.task(kb, arch).activity][end-1:end] == ["archived", "unarchived"]
    # ASAP work is taken before anything else, in the order it was marked so; it stops being ASAP
    # when its priority changes. Priorities are named or numbered.
    first_asap = K.create_task!(kb, "NE", "Urgent, asked first"; status = "ready", priority = 0, by = me)
    later_asap = K.create_task!(kb, "NE", "Urgent, asked later"; status = "ready", by = me)
    sleep(1.1)
    K.update_task!(kb, later_asap; priority = 0, by = me)
    @test K.next_task(kb, "NE") == first_asap && !isempty(K.task(kb, later_asap).asap_at)
    K.update_task!(kb, first_asap; priority = 1, by = me)
    @test K.next_task(kb, "NE") == later_asap && isempty(K.task(kb, first_asap).asap_at)
    @test (K.parse_priority("ASAP"), K.parse_priority("high"), K.parse_priority("3"), K.parse_priority(" ")) == (0, 1, 3, nothing)
    @test_throws "asap, high, normal or low" K.parse_priority("urgent")
    K.delete_task!(kb, first_asap; by = me); K.delete_task!(kb, later_asap; by = me)
    # Searching the tasks: words in titles, plans and what is said on them, with filters; the last
    # word as a prefix; references first; the index following edits, notes and deletions.
    sx = K.create_task!(kb, "NE", "Calibrate the bolometer array"; body = "Use the reference lamp.", by = me)
    K.note_task!(kb, sx, "The lamp drifts above forty kelvin"; by = bot)
    ref_of(hits) = [h.ref for h in hits]
    @test first(ref_of(K.search_tasks(kb, "bolometer"))) == sx
    @test first(K.search_tasks(kb, "bolometer")).matches[1].field == "title"
    hit = only(h for h in K.search_tasks(kb, "drifts kelvin") if h.ref == sx)
    @test hit.matches[1].field == "note" && hit.matches[1].who == "Claude for Rowan" && occursin("\x01drifts\x02", hit.matches[1].snippet)
    @test sx in ref_of(K.search_tasks(kb, "calib"))                                     # a prefix while typing
    @test !(sx in ref_of(K.search_tasks(kb, "calib ")))                                 # a whole word once a space follows
    @test sx in ref_of(K.search_tasks(kb, "\"reference lamp\""))
    @test !(sx in ref_of(K.search_tasks(kb, "\"lamp reference\"")))
    @test sx in ref_of(K.search_tasks(kb, "lamp status:backlog")) && isempty(K.search_tasks(kb, "lamp status:done"))
    @test sx in ref_of(K.search_tasks(kb, "is:open project:NE"; limit = 500)) && first(ref_of(K.search_tasks(kb, "$sx lamp"))) == sx
    n = split(sx, '-')[2]                                                               # its number alone, in its project
    @test first(ref_of(K.search_tasks(kb, n; project = "NE", meaning = nomeaning))) == sx
    @test first(ref_of(K.search_tasks(kb, "#$n project:NE"; meaning = nomeaning))) == sx
    @test !(sx in ref_of(K.search_tasks(kb, n; meaning = nomeaning)))                  # not across projects
    @test isempty(K.search_tasks(kb, "lamp project:DM")) && isempty(K.search_tasks(kb, "\"unbalanced"))
    K.update_task!(kb, sx; title = "Calibrate the spectrometer", by = me)
    @test isempty(K.search_tasks(kb, "bolometer")) && sx in ref_of(K.search_tasks(kb, "spectrometer"))
    K.delete_task!(kb, sx; by = me)
    @test isempty(K.search_tasks(kb, "spectrometer")) && isempty(K.search_tasks(kb, "drifts"))
    # By meaning as well: a task found only for what it is about shows the text that was nearest,
    # and one found both ways ranks above one found by its words alone.
    mx = K.create_task!(kb, "NE", "Install the cryostat"; by = me)
    K.note_task!(kb, mx, "Cooling takes two days"; by = bot)
    ev = K.task(kb, mx).activity[end].id
    nearest(kb, text) = [(K.task_ref(kb, mx), "e:$ev")]
    hits = K.search_tasks(kb, "refrigeration schedule"; meaning = nearest)
    @test [h.ref for h in hits] == [mx] && hits[1].matches[1].field == "note" && hits[1].matches[1].snippet == "Cooling takes two days"
    other = K.create_task!(kb, "NE", "Order the cryostat cables"; by = me)
    @test [h.ref for h in K.search_tasks(kb, "cryostat"; meaning = nearest)][1:2] == [mx, other]
    @test Set(h.ref for h in K.search_tasks(kb, "cryostat"; meaning = (kb, t) -> Tuple{Int,String}[])) == Set([mx, other])
    docs = K.task_documents(kb)
    @test docs["t:$(K.task_ref(kb, mx))"][2] == "Install the cryostat" && docs["e:$ev"] == (K.task_ref(kb, mx), "Cooling takes two days")
    @test K.point_id("t:5") == K.TASK_POINT + 5 && K.point_id("e:7") == 7
    K.delete_task!(kb, mx; by = me); K.delete_task!(kb, other; by = me)
    # A declined plan leaves the board with its subtasks, is kept among the declined (not the archive)
    # with the reason, and can come back to Proposed. Only a person declines, and only a proposal.
    plan = K.create_task!(kb, "NE", "Not now"; subtasks = ["Its step"], by = bot)
    @test_throws "Only a person" K.decline_task!(kb, plan; by = bot)
    @test_throws "Only a proposed plan" K.decline_task!(kb, arch; by = me)
    K.decline_task!(kb, plan; reason = "Out of scope", by = me)
    @test !any(t -> t.ref == plan, K.tasks(kb; project = "NE", limit = 1000)) && !any(t -> t.ref == plan, K.waiting(kb).proposed)
    @test [t.ref for t in K.tasks(kb; project = "NE", declined = true, top = true)] == [plan]
    @test !any(t -> t.ref == plan, K.tasks(kb; project = "NE", archived = true))
    @test !isempty(K.task(kb, K.task(kb, plan).subtasks_list[1].ref).declined_at)
    @test occursin("declined it: Out of scope", K.format_task(K.task(kb, plan)))
    K.decline_task!(kb, plan; undo = true, by = me)
    @test K.task(kb, plan).status == "proposed" && any(t -> t.ref == plan, K.tasks(kb; project = "NE"))
    K.delete_task!(kb, plan; by = me)
    # A knowledge base open in this process is brought up to the code's schema (as when code is
    # applied in a running service).
    # A snapshot of the database is kept first.
    push!(K.MIGRATIONS, ["CREATE TABLE migrate_open_check (x INTEGER)"])            # a migration that arrives with code
    K._KB[] = kb
    was = kb.config
    kb.config = K.with_config(kb.config; backup = K.BackupConfig(dir = mktempdir()))
    try
        K.migrate_open!()
        @test K.scalar(kb, "SELECT value FROM kv WHERE key = 'schema_version'") == string(K.schema_version())
        @test !isempty(K.query(kb, "SELECT name FROM sqlite_master WHERE name = 'migrate_open_check'"))
        kept = only(K.backups(kb.config))
        @test kept.kept && kept.name == "before-schema-$(K.schema_version())" && kept.schema == K.schema_version() - 1
    finally
        kb.config = was
        K._KB[] = nothing
        pop!(K.MIGRATIONS)
        K.execute!(kb, "DROP TABLE migrate_open_check")
        K.execute!(kb, "UPDATE kv SET value = ? WHERE key = 'schema_version'", (string(K.schema_version()),))
    end
    # A migration defined again (Revise evaluating an edited one) replaces it rather than adding one;
    # one defined early waits for those below it, and nothing is migrated while one is missing.
    n = K.schema_version()
    kept = copy(K.MIGRATIONS[n])
    @test K.migration!(n, ["SELECT 1"]) == n && K.schema_version() == n && K.MIGRATIONS[n] == ["SELECT 1"]
    K.migration!(n, kept)
    @test K.MIGRATIONS[n] == kept
    K.migration!(n + 2, ["SELECT 2"])
    @test K.schema_version() == n
    @test_throws "Migration $(n + 1) is missing" K.migrate!(kb)
    K.migration!(n + 1, ["SELECT 1"])
    @test K.schema_version() == n + 2 && K.MIGRATIONS[n + 2] == ["SELECT 2"]
    pop!(K.MIGRATIONS); pop!(K.MIGRATIONS)
    @test K.schema_version() == n
    # Each migration is defined in one place: a second definition of a number would replace the first.
    src = joinpath(pkgdir(K), "src")
    defined = [parse(Int, m[1]) for (dir, _, files) in walkdir(src) for f in files if endswith(f, ".jl")
               for m in eachmatch(r"^migration!\((\d+),"m, read(joinpath(dir, f), String))]
    @test allunique(defined) && sort(defined) == 1:n
    # Pages follow changes: a wait answers at once when it is behind, wakes on the next change, and
    # gives up after its timeout.
    v = K.TASKS_VERSION[]
    @test K.wait_tasks_changed(v - 1) == v
    waiter = @async K.wait_tasks_changed(v; timeout = 10)
    sleep(0.3); K.note_task!(kb, "NE-1", "A change to wake the page"; by = me)
    @test timedwait(() -> istaskdone(waiter), 5) == :ok && fetch(waiter) > v
    t0 = time(); @test K.wait_tasks_changed(K.TASKS_VERSION[]; timeout = 0.5) == K.TASKS_VERSION[] && time() - t0 >= 0.4
    # New tasks go into the project's active milestone, subtasks into their parent's.
    K.create_milestone!(kb, "NE", "Now"); K.create_milestone!(kb, "NE", "Later")
    K.set_active_milestone!(kb, "NE", "Now")
    @test only(p for p in K.projects(kb) if p.key == "NE").active_milestone == "Now" && any(m -> m.name == "Now" && m.active, K.milestones(kb, "NE"))
    plain = K.create_task!(kb, "NE", "Goes into Now"; by = me)
    given = K.create_task!(kb, "NE", "Goes into Later"; milestone = "Later", subtasks = ["Follows its parent"], by = me)
    @test K.task(kb, plain).milestone == "Now" && K.task(kb, given).milestone == "Later"
    @test K.task(kb, K.task(kb, given).subtasks_list[1].ref).milestone == "Later"
    K.set_active_milestone!(kb, "NE", "")
    @test K.task(kb, K.create_task!(kb, "NE", "No milestone"; by = me)).milestone == ""
    # Marking a milestone done archives its completed tasks, with their subtasks; an unfinished one
    # stays on the board until it is completed. It is no longer the active milestone.
    K.set_active_milestone!(kb, "NE", "Later")
    # A task is done only with everything under it: refused while a subtask is open, unless they go too.
    sub = K.task(kb, given).subtasks_list[1].ref
    deeper = K.create_task!(kb, "NE", "Under the subtask"; parent = sub, by = me)
    @test (K.task(kb, given).subtasks, K.task(kb, given).subtasks_done) == (2, 0)          # every level below it
    @test_throws "has subtasks not done ($sub, $deeper)" K.update_task!(kb, given; status = "done", by = me)
    @test K.task(kb, given).status != "done"
    K.update_task!(kb, given; status = "done", with_subtasks = true, by = me)
    @test K.task(kb, sub).status == "done" && K.task(kb, deeper).status == "done" && K.task(kb, given).subtasks_done == 2
    @test K.task(kb, deeper).activity[end].kind == "status"
    # Only what is done goes under a done task: moving or adding anything else there is refused,
    # while a task done in the same move may go.
    loose = K.create_task!(kb, "NE", "Not done yet"; by = me)
    @test_throws "only what is done goes under a done task" K.update_task!(kb, loose; parent = given, by = me)
    K.update_task!(kb, loose; status = "done", parent = given, by = me)
    @test K.task(kb, loose).parent == given
    # Work added under a finished task sends it back, and a task leaving Done reopens the done tasks
    # above it; agents take work sent back before anything new.
    closed = K.create_task!(kb, "NE", "Closed one"; status = "done", subtasks = ["Its piece"], by = me)
    piece = K.task(kb, closed).subtasks_list[1].ref
    late = K.create_task!(kb, "NE", "Late addition"; parent = closed, status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    @test K.task(kb, closed).status == "in_progress" && K.task(kb, closed).sent_back && !K.task(kb, late).sent_back
    K.update_task!(kb, late; status = "done", by = me)
    K.update_task!(kb, closed; status = "done", by = me)
    K.update_task!(kb, piece; status = "in_progress", by = me)
    @test K.task(kb, closed).status == "in_progress"
    K.delete_task!(kb, closed; by = me)
    # Sending work back from review: back to its agent, with the request and what to add.
    rev = K.create_task!(kb, "NE", "Under review"; status = "review", assignee = "agent:Claude", by = me)
    @test_throws "Say what is needed" K.send_back!(kb, rev; request = " ", by = me)
    @test_throws "Only a person" K.send_back!(kb, rev; request = "More", by = bot)
    K.send_back!(kb, rev; request = "Cover the edge cases.", subtasks = ["Empty input", ""], by = me)
    r = K.task(kb, rev)
    @test r.status == "in_progress" && r.assignee == "agent:Claude" && r.sent_back
    @test [(x.title, x.status, x.assignee) for x in r.subtasks_list] == [("Empty input", "ready", "agent:Claude")]
    @test K.next_task(kb, "NE") == rev
    # Not while a task still open blocks it.
    blocker = K.create_task!(kb, "NE", "Blocks the rework"; status = "backlog", by = me)
    K.link_task!(kb, blocker, "blocks", rev; by = me)
    @test K.next_task(kb, "NE") != rev
    K.link_task!(kb, blocker, "blocks", rev; remove = true, by = me)
    K.delete_task!(kb, blocker; by = me)
    @test K.next_task(kb, "NE") == rev
    @test startswith(K.format_task(r), "Sent back from review by Rowan, who wrote:\n> Cover the edge cases.")
    K.update_task!(kb, K.task(kb, rev).subtasks_list[1].ref; status = "done", by = me)
    K.update_task!(kb, rev; status = "review", by = bot)
    @test !K.task(kb, rev).sent_back && K.next_task(kb, "NE") != rev
    fresh = K.create_task!(kb, "NE", "Fresh"; by = me)
    @test_throws "not in review" K.send_back!(kb, fresh; request = "x", by = me)
    K.delete_task!(kb, fresh; by = me)
    K.delete_task!(kb, rev; by = me)
    unfinished = K.create_task!(kb, "NE", "Unfinished in Later"; milestone = "Later", by = me)
    K.finish_milestone!(kb, "NE", "Later"; by = me)
    @test !isempty(K.task(kb, given).archived_at) && !isempty(K.task(kb, K.task(kb, given).subtasks_list[1].ref).archived_at)
    @test isempty(K.task(kb, unfinished).archived_at) && only(p for p in K.projects(kb) if p.key == "NE").active_milestone == ""
    @test only(m for m in K.milestones(kb, "NE") if m.name == "Later").closed
    @test K.task(kb, given).activity[end].who == "Milestone Later"
    K.update_task!(kb, unfinished; status = "done", by = me)
    @test !isempty(K.task(kb, unfinished).archived_at)
    # A milestone's date passing changes nothing.
    K.create_milestone!(kb, "NE", "Past"; due = "2000-01-01")
    past = K.create_task!(kb, "NE", "Done in a past milestone"; milestone = "Past", by = me)
    K.update_task!(kb, past; status = "done", by = me)
    @test isempty(K.task(kb, past).archived_at)
    K.finish_milestone!(kb, "NE", "Later"; reopen = true, by = me)
    # Completing a milestone settles its unfinished tasks as decided: done with what is under them
    # (then archived with the rest), or to the backlog, into another milestone.
    K.create_milestone!(kb, "NE", "Sprint"); K.create_milestone!(kb, "NE", "Next sprint")
    finish_me = K.create_task!(kb, "NE", "Finish me"; milestone = "Sprint", status = "in_progress", subtasks = ["Its part"], by = me)
    carry_me = K.create_task!(kb, "NE", "Carry me over"; milestone = "Sprint", status = "ready", by = me)
    @test_throws "either marked done or moved" K.finish_milestone!(kb, "NE", "Sprint";
        decisions = [(; ref = carry_me, action = "drop", milestone = "")], by = me)
    # Only the project's own tasks: another's is refused as one that is not there, and nothing changes.
    K.create_project!(kb, "Neighbour"; key = "NB", by = me)
    theirs = K.create_task!(kb, "NB", "Theirs"; status = "ready", by = me)
    for ref in (theirs, "NB-999")
        @test_throws "No task $ref in NE" K.finish_milestone!(kb, "NE", "Sprint";
            decisions = [(; ref, action = "done", milestone = "")], by = me)
    end
    @test K.task(kb, theirs).status == "ready" && !only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed
    K.finish_milestone!(kb, "NE", "Sprint"; decisions = [(; ref = finish_me, action = "done", milestone = ""),
                                                         (; ref = carry_me, action = "backlog", milestone = "Next sprint")], by = me)
    @test K.task(kb, finish_me).status == "done" && !isempty(K.task(kb, finish_me).archived_at)
    @test K.task(kb, K.task(kb, finish_me).subtasks_list[1].ref).status == "done"
    c = K.task(kb, carry_me)
    @test c.status == "backlog" && c.milestone == "Next sprint" && isempty(c.archived_at)
    # The project's history: milestones done, newest first, with the work finished in them, and other
    # archived work by day; a milestone reopened leaves it.
    h = K.project_history(kb, "NE")
    sprint = only(m for m in h.milestones if m.name == "Sprint")
    @test !isempty(sprint.closed_at) && [t.ref for t in sprint.tasks] == [finish_me]
    @test only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed_at == sprint.closed_at
    @test all(a -> all(t -> !isempty(t.archived_at) && startswith(t.archived_at, a.day), a.tasks), h.archived)
    # The review: totals, the columns over time in readable steps, and the milestones' spans.
    rv = K.project_review(kb, "NE")
    @test rv["step"] == "hour" && rv["stats"]["done"] == count(t -> t.status == "done", K.tasks(kb; project = "NE", limit = 5000)) +
          count(t -> t.status == "done", K.tasks(kb; project = "NE", archived = true, limit = 5000))
    last_cols = rv["buckets"][end]["columns"]
    @test sum(values(last_cols)) == rv["stats"]["done"] + rv["stats"]["open"] && last_cols["review"] == rv["stats"]["in_review"]
    @test any(m -> m["name"] == "Sprint" && !isempty(m["closed_at"]), rv["milestones"])
    # One closed before completion times were kept, with no work finished in it, ends where it began,
    # however recently its open work changed.
    K.create_milestone!(kb, "NE", "Shelved")
    shelf = K.create_task!(kb, "NE", "Someday"; milestone = "Shelved", by = me)
    K.execute!(kb, "UPDATE milestones SET closed = 1, closed_at = NULL WHERE name = 'Shelved'")
    K.update_task!(kb, shelf; title = "Someday, maybe", by = me)
    shelved = only(m for m in K.project_review(kb, "NE")["milestones"] if m["name"] == "Shelved")
    @test shelved["closed_at"] == shelved["created_at"]
    K.delete_task!(kb, shelf; by = me)
    later =K.project_review(kb, "NE"; now = K.Dates.now(K.Dates.UTC) + K.Dates.Day(10))
    @test later["step"] == "day" && length(later["buckets"]) in 11:12
    K.finish_milestone!(kb, "NE", "Sprint"; reopen = true, by = me)
    @test !any(m -> m.name == "Sprint", K.project_history(kb, "NE").milestones)
    @test isempty(only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed_at)
    @test !only(m for m in K.milestones(kb, "NE") if m.name == "Later").closed
    who = K.people(kb)
    @test any(p -> p.id == K.AGENT_ASSIGNEE && p.agent && p.label == "Claude (agent)", who)
    # An agent by its id or name; one that does not exist is refused, not added to the list. Without
    # accounts, a person is whoever is named.
    @test K.assignee_id(kb, "Claude (agent)") == K.assignee_id(kb, "Claude") == "agent:Claude" && K.assignee_id(kb, "rowan") == R
    @test_throws "No one called agent:Claudea" K.update_task!(kb, "NE-1"; assignee = "agent:Claudea", by = me)
    @test_throws "No one called Bea" K.assignee_id(kb, "Bea")
    @test [p.id for p in K.people(kb) if p.agent] == K.AGENTS

    # The API behind the Projects page: a person's changes, and the board read back.
    api(method, path, body = nothing) = (r = K.handle(kb, K.HTTP.Request(method, path, ["Content-Type" => "application/json"],
                                                                         body === nothing ? "" : K.JSON.json(body)));
                                         (r.status, K.JSON.parse(String(r.body))))
    @test api("POST", "/api/projects", Dict("name" => "Web", "key" => "web"))[2]["key"] == "WEB"
    s, t = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Draw the board"))
    @test s == 200 && t["ref"] == "WEB-1" && t["status"] == "backlog" && !t["by_agent"]
    @test api("POST", "/api/tasks/WEB-1", Dict("status" => "in_progress", "blocked" => "Waiting on fonts"))[2]["blocked"] == "Waiting on fonts"
    @test api("POST", "/api/tasks/WEB-1/notes", Dict("text" => "Looks good"))[2]["activity"][end]["kind"] == "comment"
    @test api("POST", "/api/tasks/WEB-1/notes", Dict("text" => "Why fonts?", "kind" => "question"))[2]["activity"][end]["kind"] == "question"
    @test api("POST", "/api/tasks/WEB-1/notes", Dict("text" => "Done it", "kind" => "progress"))[1] == 400   # an agent's report
    # What waits on the person comes as lists, also those that are empty.
    s, w = api("GET", "/api/tasks/waiting")
    @test s == 200 && all(v -> v isa AbstractVector, values(w)) && any(isempty, values(w)) && haskey(w, "findings")
    # Declining a proposal through the API: listed among the declined with why, and brought back.
    prop = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Maybe later", "status" => "proposed"))[2]["ref"]
    @test api("POST", "/api/tasks/$prop/decline", Dict("reason" => "Not this term"))[1] == 200
    s, d = api("GET", "/api/projects/WEB/declined")
    @test s == 200 && [(x["ref"], x["reason"]) for x in d] == [(prop, "Not this term")]
    @test api("POST", "/api/tasks/$prop/decline", Dict("undo" => true))[2]["status"] == "proposed"
    api("POST", "/api/tasks/$prop/delete", Dict())
    # Sending a reviewed task back through the API.
    rv = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Reviewed", "status" => "review"))[2]["ref"]
    s, t = api("POST", "/api/tasks/$rv/send-back", Dict("request" => "Add the legend.", "subtasks" => ["Legend"]))
    @test s == 200 && t["status"] == "in_progress" && t["sent_back"] && t["subtasks_list"][1]["title"] == "Legend"
    @test api("POST", "/api/tasks/$rv/send-back", Dict("request" => "Again"))[1] == 400            # not in review now
    api("POST", "/api/tasks/$rv/delete", Dict())
    s, b = api("POST", "/api/projects/WEB", Dict("description" => "The board's web page."))
    @test s == 200 && b["project"]["description"] == "The board's web page."
    @test api("GET", "/api/projects/WEB")[2]["milestones"] == []   # an empty list, before there are any
    @test api("GET", "/api/projects/FNREF1")[1] == 404                       # a key no project has
    # Findings through the API: made, listed, given evidence (named), changed, and their versions.
    s, f = api("POST", "/api/findings", Dict("project" => "WEB", "claim" => "The board loads fast"))
    @test s == 200 && f["ref"] == "WEB-F1" && f["status"] == "draft"
    @test [(x["ref"], x["page"]) for x in api("GET", "/api/findings?project=WEB")[2]] == [("WEB-F1", K.ref_link(kb.config, "WEB-F1"))]
    s, f = api("POST", "/api/findings/WEB-F1/evidence", Dict("kind" => "task", "target" => "WEB-1"))
    @test s == 200 && only(f["sources"])["label"] == "Draw the board" && only(f["sources"])["evidence"] == only(f["evidence"])["id"]
    @test api("POST", "/api/findings/WEB-F1", Dict("status" => "contested"))[1] == 400          # without a reason
    s, f = api("POST", "/api/findings/WEB-F1", Dict("status" => "contested", "reason" => "Measured on one machine"))
    @test s == 200 && f["status_reason"] == "Measured on one machine"
    api("POST", "/api/findings/WEB-F1", Dict("status" => "draft"))
    s, f = api("POST", "/api/findings/WEB-F1", Dict("status" => "accepted"))
    @test s == 200 && f["status"] == "accepted" && f["versions"] == 3 && length(api("GET", "/api/findings/WEB-F1/versions")[2]) == 3
    @test api("POST", "/api/findings/WEB-F1/evidence/$(only(f["evidence"])["id"])/delete", Dict())[2]["evidence"] == []
    @test api("GET", "/api/findings/WEB-F9")[1] == 404 && api("GET", "/api/findings")[1] != 200
    # Started from a task, which is its first source; the board counts the project's findings.
    s, f = api("POST", "/api/findings", Dict("project" => "WEB", "claim" => "Cards redraw only when changed", "task" => "WEB-1"))
    @test s == 200 && [(x["kind"], x["target"]) for x in f["sources"]] == [("task", "WEB-1")]
    @test api("GET", "/api/projects/WEB")[2]["findings"] == 2
    @test [x["ref"] for x in api("GET", "/api/findings?project=WEB&q=redraw")[2]] == ["WEB-F2"]
    # The project's map, as a notebook reads it, with the task the new finding rests on.
    m = K.read_project_map(api("GET", "/api/projects/WEB/map")[2])
    @test isempty(m.code)                                                             # no codebase
    @test m.key == "WEB" && haskey(m.tasks, "WEB-1") && any(f -> f.ref == "WEB-F2" && f.tasks == ["WEB-1"], m.findings)
    @test api("POST", "/api/findings/WEB-F1/archive", Dict())[2]["archived_at"] != "" && api("GET", "/api/projects/WEB")[2]["findings"] == 1
    @test [x["ref"] for x in api("GET", "/api/findings?project=WEB&archived=1")[2]] == ["WEB-F1"]
    @test api("POST", "/api/findings/WEB-F1/archive", Dict("restore" => true))[2]["archived_at"] == ""
    @test api("POST", "/api/findings/WEB-F1/delete", Dict())[1] == 400                     # accepted: archived, not deleted
    @test api("POST", "/api/findings/WEB-F2/delete", Dict())[2]["deleted"] == "WEB-F2" && api("GET", "/api/findings/WEB-F2")[1] == 404
    s, found = api("GET", "/api/tasks/search?q=draw&project=WEB")
    @test s == 200 && found[1]["ref"] == "WEB-1" && found[1]["matches"][1]["field"] == "title"
    s, found = api("GET", "/api/tasks/references?q=draw")
    @test s == 200 && Dict("kind" => "task", "target" => "WEB-1", "label" => "WEB-1", "detail" => "Draw the board") in found
    @test api("POST", "/api/tasks/WEB-1/links", Dict("kind" => "paper", "target" => "2402.00785"))[2]["links"][1]["target"] == "2402.00785"
    @test api("POST", "/api/projects/WEB/milestones", Dict("name" => "v1", "due" => "2026-12-01"))[1] == 200
    s, b = api("GET", "/api/projects/web")
    @test s == 200 && [x["ref"] for x in b["tasks"]] == ["WEB-1"] && b["milestones"][1]["name"] == "v1" && length(b["statuses"]) == 6
    @test api("POST", "/api/tasks/WEB-1", Dict("status" => "nowhere"))[1] == 400
    @test api("GET", "/api/tasks/WEB-1")[2]["status"] == "in_progress"
    @test api("POST", "/api/tasks/WEB-1/delete", Dict())[2]["deleted"] == 1 && api("GET", "/api/tasks/WEB-1")[1] == 404
    # Starting, the service answers the board's first requests once, so the first person need not wait.
    @test K.warm_up(kb) >= 10

    # The agents' tools: plans proposed, refusals as answers, and changes recorded for whom the agent works.
    K._KB[] = kb
    try
        tools = Dict(t.name => t.f for t in K.TOOLS[])
        # Whom an agent works for comes from its MCP session (see `mcp_person`), not from the call.
        @test !any(f -> any(m -> :by in Base.kwarg_decl(m), methods(f)), values(tools))
        K.MCP_CALLERS["s-ada"] = (K.Caller(nothing, "Ada", "", Set(K.PERMISSION_NAMES), :token, nothing), K.Dates.now())
        as_ada(f) = task_local_storage(f, :gate_caller, "s-ada")
        # An agent working for someone outside a project does not reach it.
        K.MCP_CALLERS["s-bea"] = (K.Caller(nothing, "Bea", "", Set(["tasks.view", "tasks.edit"]), :token, nothing), K.Dates.now())
        as_bea(f) = task_local_storage(f, :gate_caller, "s-bea")
        @test startswith(as_bea(() -> tools["plan"]("DM", "Not mine")), "⛔ No project DM")
        @test startswith(as_bea(() -> tools["task"]("DM-1")), "⛔ No project DM") && !occursin("DM:", as_bea(() -> tools["projects"]()))
        # A shared service serving /mcp refuses a call from no one it knows, rather than act as whoever
        # runs it, and an agent it opened for someone acts with that person's access and no more. One
        # giving its tools to this machine's sessions instead (`--kaimon`) acts for whoever runs it.
        K.SHARED_MODE[] = true
        try
            @test occursin("DM-1 [", tools["task"]("DM-1"))
            K.EMBEDDED[] = K.EmbeddedKaimon(; port = 1, key = "k", config_dir = mktempdir(), cache_dir = mktempdir())
            @test startswith(tools["task"]("DM-1"), "⛔ Not permitted: this tool call is from no one the service knows")
            @test startswith(tools["task_attach"]("DM-1"; path = "~/.ssh/id_ed25519"), "⛔ Not permitted")
            K.act_for!("zemi-chat-c1", K.session_owner("s-bea"))
            task_local_storage(:gate_agent_id, "zemi-chat-c1") do
                @test startswith(tools["task"]("DM-1"), "⛔ No project DM")
            end
            K.stop_acting!("zemi-chat-c1")
            task_local_storage(:gate_agent_id, "zemi-chat-c1") do
                @test startswith(tools["task"]("DM-1"), "⛔ Not permitted")
            end
        finally
            K.SHARED_MODE[] = false
            K.EMBEDDED[] = nothing
        end
        out = as_ada(() -> tools["plan"]("DM", "Survey the field"; body = "Find the key papers.", subtasks = "- Search\n- Read the top five\n\n"))
        @test occursin("DM-6 proposed, with 2 subtask(s)", out) && occursin("## Subtasks", out) && occursin("Claude for Ada (agent)", out)
        @test startswith(tools["task_update"]("DM-6"; status = "ready"), "⛔ DM-6 waits for a person's approval")
        @test occursin("DM-1 [In progress", tools["tasks"](; project = "DM")) && !occursin("DM-7", tools["tasks"](; project = "DM"))
        @test occursin("DM-7", tools["tasks"](; project = "DM", all = true))
        noted = as_ada(() -> tools["task_note"]("dm-6", "Looked at the arXiv lists"))
        @test occursin("Noted on DM-6 (note ", noted)
        n = parse(Int, match(r"note (\d+)", noted)[1])
        @test as_ada(() -> tools["task_note_edit"]("DM-6", n, "Looked at the arXiv listings")) == "Edited note $n on DM-6."
        stamp = only(K.note_history(kb, n)).at
        @test occursin("[note $n, edited $stamp]: reported: Looked at the arXiv listings", tools["task"]("DM-6"))
        @test occursin("DM: Demo · ", tools["projects"](; path = root)) && occursin("No project for", tools["projects"](; path = tempdir()))
        @test occursin("First · due 2026-11-01 · 0/1 done", tools["milestones"]("DM"))
        @test startswith(tools["task"]("DM-404"), "⛔ No task DM-404")
        @test occursin("made active", tools["milestone_create"]("DM", "Second"; active = true))
        @test occursin("Second · 0/0 done · active", tools["milestones"]("DM")) && occursin("active milestone Second", tools["projects"]())
        @test occursin("First is DM's active milestone", tools["milestone_activate"]("DM", "First"))
        @test tools["milestone_update"]("DM", "Second"; due = "2026-11-20") == "Milestone Second of DM: due 2026-11-20."
        @test tools["milestone_update"]("DM", "Second"; due = "none") == "Milestone Second of DM: no end date."
        @test occursin("First is done", tools["milestone_done"]("DM", "First")) && occursin("open again", tools["milestone_done"]("DM", "First"; reopen = true))
        tools["milestone_activate"]("DM", "First")
        # A task sent back from review says so first, with what the person wrote.
        K.update_task!(kb, "DM-1"; status = "review", by = bot)
        K.note_task!(kb, "DM-1", "The second step misses the point."; by = me)
        K.update_task!(kb, "DM-1"; status = "ready", by = me)
        @test startswith(tools["task"]("DM-1"), "Sent back from review by Rowan, who wrote:\n> The second step misses the point.")
        K.update_task!(kb, "DM-1"; status = "in_progress", by = bot)
        @test startswith(tools["task"]("DM-1"), "Sent back")                  # while it is being reworked
        @test K.next_task(kb, "DM") == "DM-1"                                    # rework first
        K.update_task!(kb, "DM-1"; status = "review", by = bot)
        @test !startswith(tools["task"]("DM-1"), "Sent back")

        # What to work on next: approved, unblocked, highest priority first; taking it starts it.
        K.update_task!(kb, "DM-3"; status = "done", by = me)
        @test occursin("Nothing approved", tools["next_task"]("DM")) && occursin("task_wait", tools["next_task"]("DM"))
        # A project's description, set by its people, comes with work to do, not with nothing.
        K.update_project!(kb, "DM"; description = "Demo work: keep plans short.", by = me)
        @test startswith(tools["next_task"]("DM"), "Nothing approved")
        @test_throws "Only a person" K.update_project!(kb, "DM"; description = "Mine now", by = bot)
        # With nothing to do, an agent waits for people: it hears what a person does, not what agents do.
        waiter = @async tools["task_wait"]("DM"; minutes = 0.5)
        sleep(0.3)
        K.note_task!(kb, "DM-1", "Agent chatter"; by = bot)
        sleep(0.3)
        @test !istaskdone(waiter)
        @test [w.agent for w in K.agents_at_work(kb, "DM").waiting] == [K.tool_actor().name]   # shown on the board while it waits
        K.note_task!(kb, "DM-1", "Go ahead with it"; by = me)
        @test timedwait(() -> istaskdone(waiter), 10) == :ok
        heard = fetch(waiter)
        @test occursin("DM-1", heard) && occursin("Rowan wrote: Go ahead with it", heard) && !occursin("chatter", heard)
        @test startswith(tools["task_wait"]("DM"; minutes = 0.01), "Nothing from people on DM")
        K.create_task!(kb, "DM", "Low"; status = "ready", priority = 3, by = me)                    # DM-9
        @test startswith(tools["next_task"]("DM"), "## Project DM: context from its people\n\nDemo work: keep plans short.")
        K.update_project!(kb, "DM"; description = "", by = me)
        @test !startswith(tools["next_task"]("DM"), "## Project")
        # Work approved before the wait began ends it at once: approving it was not missed.
        @test startswith(tools["task_wait"]("DM"; minutes = 5.0), "In DM, waiting for you already: DM-9 is approved and unblocked")
        K.create_task!(kb, "DM", "Waiting"; status = "ready", priority = 1, by = me)                # DM-10
        K.create_task!(kb, "DM", "Urgent"; status = "ready", priority = 1, by = me)                 # DM-11
        K.link_task!(kb, "DM-5", "blocks", "DM-10"; by = me)                                         # DM-5 is open
        @test K.next_task(kb, "DM") == "DM-11"
        out = as_ada(() -> tools["next_task"]("DM"; take = true))
        @test K.task(kb, "DM-11").status == "in_progress" && K.task(kb, "DM-11").assignee == K.AGENT_ASSIGNEE
        # A task in a project with a codebase comes with how its commits name it; one in a project without, not.
        @test startswith(out, "Commits in DM's codebase that do this task end with a trailer line, `Tasks: DM-11`") &&
              occursin("\n\nTaken: DM-11", out) && only(K.commit_relations("Do it\n\nTasks: DM-11")) == ("DM-11" => "part")
        K.create_project!(kb, "Plain"; key = "PL", by = me)
        @test K.commit_naming("PL-1") == "" && K.commit_naming("dm-11") == K.commit_naming("DM-11") != ""
        K.update_task!(kb, "DM-5"; status = "done", by = me)                                         # DM-10 unblocked
        @test K.next_task(kb, "DM") == "DM-10"
        @test isempty(K.agents_at_work(kb, "DM").waiting)
        # What agents are at work on: tasks in progress they changed or read lately, and those above them.
        step = K.create_task!(kb, "DM", "A step"; parent = "DM-11", status = "in_progress", by = me)
        as_ada(() -> tools["task"](step))
        at = K.agents_at_work(kb, "DM").tasks
        @test [(a.ref, a.agent, a.via) for a in at] == [(step, "Claude for Ada", ""), ("DM-11", "Claude for Ada", step)]
        K.update_task!(kb, step; status = "done", by = me)
        @test [a.ref for a in K.agents_at_work(kb, "DM").tasks] == ["DM-11"]

        # Attachments: a file on this machine by its path (for an agent running here), or its bytes.
        file = tempname() * ".png"
        write(file, UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3])
        @test occursin("(note ", tools["task_attach"]("DM-11"; path = file, caption = "The scan"))
        @test startswith(last(K.task(kb, "DM-11").activity).text, "The scan\n\n![The scan](media/")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; path = file)), "⛔ A path is read on the knowledge base's machine")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; data = K.base64encode(UInt8[5, 6]), name = "data.csv")), "Attached data.csv")
        @test occursin("[data.csv](media/", last(K.task(kb, "DM-11").activity).text)
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; data = "eA==")), "⛔ Name the file")
        # Local paths in Markdown: kept and linked by address for an agent here, refused for one elsewhere
        # (which cannot be read here) naming the upload tool; links to the site's pages are left alone.
        tools["task_note"]("DM-11", "Here: ![p]($file) and [site](/kb/index.html)")
        here = last(K.task(kb, "DM-11").activity).text
        @test occursin("![p](media/", here) && occursin("[site](/kb/index.html)", here)
        refused = as_ada(() -> tools["task_note"]("DM-11", "Mine: ![p]($file)"))
        @test startswith(refused, "⛔") && occursin("media_upload", refused) && !occursin("Mine:", last(K.task(kb, "DM-11").activity).text)
        @test startswith(tools["task_note"]("DM-11", "Gone: ![p](/tmp/no-such-figure.png)"), "⛔ No file /tmp/no-such-figure.png")
        # A file uploaded from elsewhere is attached by its reference.
        a = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 9], "wave.png"; by = "Claude for Ada", project = "DM")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; media = a.address, caption = "The wave")), "Attached wave.png")
        # One the caller may not have (of no project they see, attached by someone else) is not there for them.
        hidden = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 10], "hidden.png"; by = "someone")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; media = hidden.address)), "⛔ No file")
        @test isempty(K.query(kb, "SELECT 1 FROM media_projects WHERE hash = ?", (hidden.hash,)))
        @test occursin("![The wave]($(a.address))", last(K.task(kb, "DM-11").activity).text)
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; media = "media/$("0"^64)/x.png")), "⛔ No file")
        # The link is the service's, or where this process serves the knowledge base.
    K.SERVED_AT[] = "http://localhost:8123"
    link = try as_ada(() -> tools["media_upload"]("DM-11"; name = "fig.png")) finally K.SERVED_AT[] = "" end
    @test occursin("curl -sS -T fig.png \"http", link)
        # Reading a task shows the agent its images, after the text.
        seen = tools["task"]("DM-11")
        @test startswith(seen, K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL) && occursin("\"mimeType\":\"image/png\"", seen)
        @test !startswith(tools["task"]("DM-1"), K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL)          # none to show
        # The files it has besides are listed with how to see them, and `media` opens each: a PDF's text and
        # a page drawn, a text file's text, an SVG drawn; not one the caller may not have.
        sentinel = K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL
        text_of(r) = startswith(r, sentinel) ? K.JSON.parse(r[ncodeunits(sentinel)+1:end])["content"][1]["text"] : r
        dir = mktempdir()
        page_file(n, text) = (f = joinpath(dir, "p$n.txt");
                              write(f, "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 10 Tf 72 700 Td ($text) Tj ET\n"); f)
        run(`$MUTOOL create -o $(joinpath(dir, "scan.pdf")) $(page_file(1, "Tide gauge readings.")) $(page_file(2, "Second page."))`)
        pdf = K.add_media!(kb, read(joinpath(dir, "scan.pdf")), "scan.pdf"; by = "Ada", project = "DM")
        csv = K.add_media!(kb, Vector{UInt8}("depth,temp\n1,12.5\n"), "readings.csv"; by = "Ada", project = "DM")
        svg = K.add_media!(kb, Vector{UInt8}("<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'><rect width='40' height='20' fill='red'/></svg>"),
                           "box.svg"; by = "Ada", project = "DM")
        # Reusing these bytes keeps the first upload time on the file and in both tool outputs.
        first_upload = "2026-01-07T23:55:04Z"
        K.execute!(kb, "UPDATE media SET added_at = ? WHERE hash = ?", (first_upload, csv.hash))
        reused = K.add_media!(kb, Vector{UInt8}("depth,temp\n1,12.5\n"), "copy.csv"; by = "Rowan", project = "PL")
        @test reused.hash == csv.hash
        tools["task_note"]("DM-11", "The readings: [scan]($(pdf.address)) and [table]($(csv.address))")
        listed = text_of(tools["task"]("DM-11"))
        @test occursin("## Files attached, not shown here", listed) && occursin("`$(pdf.address)`: a PDF", listed) &&
              occursin("media(\"$(pdf.address)\")", listed) && occursin("`$(csv.address)`: text", listed)
        @test occursin("first uploaded $first_upload", only(filter(line -> startswith(line, "- `$(csv.address)`"), split(listed, '\n'))))
        @test occursin("first uploaded $first_upload by Ada", tools["media"](reused.address))
        opened = tools["media"](pdf.address)
        @test occursin("Tide gauge readings.", text_of(opened)) && occursin("2 pages", text_of(opened)) && occursin("\"mimeType\":\"image/png\"", opened)
        second = tools["media"](pdf.address; page = 2)
        @test occursin("Page 2 of 2", text_of(second)) && occursin("Second page.", text_of(second)) && !occursin("Tide gauge", text_of(second))
        @test startswith(tools["media"](pdf.address; page = 3), "⛔ scan.pdf has no page 3")
        @test occursin("depth,temp\n1,12.5", tools["media"](csv.address))
        @test occursin("\"mimeType\":\"image/png\"", tools["media"](svg.address))
        @test startswith(as_ada(() -> tools["media"](hidden.address)), "⛔ No file")
        @test startswith(tools["media"]("scan.pdf"), "⛔ A file is named media/")

        # Findings: an agent drafts one from its task, cites and adds sources; a person accepts it.
        @test as_ada(() -> tools["finding_draft"]("DM", "The key papers agree on the method"; task = "DM-11",
                                                    body = "Both @arXiv:2402.00785 and @DM-1 say so.")) == "Drafted DM-F1."
        @test startswith(as_bea(() -> tools["finding_draft"]("DM", "Not mine")), "⛔ No project DM")
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", "result:0.42"; detail = "[1]")), "⛔ detail is a JSON object")
        added = as_ada(() -> tools["finding_evidence"]("DM-F1", "result:0.42"; detail = "{\"notebook\": \"scan.jl\"}"))
        @test startswith(added, "Added source ")
        out = tools["finding"]("dm-f1")
        @test startswith(out, "DM-F1 [draft] The key papers agree on the method") && occursin("By Claude for Ada (agent)", out)
        @test occursin("- [", out) && occursin("] task DM-11 (Urgent)", out) && occursin("result 0.42; notebook scan.jl", out)
        @test occursin("task DM-1 (", out) && occursin(", cited", out)
        noted = as_ada(() -> tools["finding_evidence"]("DM-F1", "@DM-11"; note = "Its scan **agrees**."))
        @test startswith(noted, "Added source ") && occursin("\n  Its scan **agrees**.\n", tools["finding"]("DM-F1"))
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", "@DM-11 and @DM-1")), "⛔ Name one source")
        @test as_ada(() -> tools["finding_update"]("DM-F1"; claim = "The key papers agree")) == "Updated DM-F1."
        @test occursin("DM-F1 [draft] The key papers agree", tools["findings"]("DM"))
        # Served, the answers give the addresses of the pages they name, to hand people.
        K.SERVED_AT[] = "https://kb.example.org"
        try
            at = "https://kb.example.org"
            @test endswith(tools["findings"]("DM"), "The key papers agree\n  $at/findings#DM-F1")
            out = tools["finding"]("DM-F1")
            @test occursin("\nPage: $at/findings#DM-F1\n", out) && occursin("\n  $at/projects#DM-11\n", out)
            @test as_ada(() -> tools["finding_update"]("DM-F1"; claim = "The key papers agree")) == "Updated DM-F1.\n  $at/findings#DM-F1"
            @test occursin("Page: $at/projects#DM-11", tools["task"]("DM-11"))   # (with images, the answer is JSON)
            @test K.document_link(kb.config, "2402.00785") == "$at/kb/papers/2402-00785"
            @test K.document_link(kb.config, "rec-upload-a") == "$at/kb/records/rec-upload-a"
            @test K.site_link(kb.config, "/kb/code/code-kb/") == "$at/kb/code/code-kb/"
        finally
            K.SERVED_AT[] = ""
        end
        K.update_finding!(kb, "DM-F1"; status = "accepted", by = me)
        @test startswith(as_ada(() -> tools["finding_update"]("DM-F1"; body = "More")), "⛔ DM-F1 is accepted")
        n = parse(Int, match(r"Added source (\d+)", added)[1])
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", ""; remove = n)), "⛔ DM-F1 is not a draft")
        K.update_finding!(kb, "DM-F1"; status = "contested", reason = "Only two papers.", by = me)
        @test occursin("\nContested by Rowan: Only two papers.\n", tools["finding"]("DM-F1"))
        # Comments: an agent's, then corrected, shown in the finding's activity with its changes.
        said = as_ada(() -> tools["finding_comment"]("DM-F1", "A third paper agrees: @arXiv:2402.00785"))
        n = parse(Int, match(r"comment (\d+)", said)[1])
        @test startswith(as_ada(() -> tools["finding_comment"]("DM-F1", "A third paper agrees."; note = n)), "Edited comment")
        out = tools["finding"]("DM-F1")
        @test occursin("## Activity", out) && occursin("Claude for Ada (agent): wrote [comment $n, edited]: A third paper agrees.", out) &&
              occursin("moved it from accepted to contested: Only two papers.", out)
        # An image in a comment is shown with the finding, and a PDF listed.
        tools["finding_comment"]("DM-F1", "The wave: ![wave]($(a.address)), and [the scan]($(pdf.address))")
        out = tools["finding"]("DM-F1")
        @test startswith(out, sentinel) && occursin("\"mimeType\":\"image/png\"", out) && occursin("`$(pdf.address)`: a PDF", text_of(out))
        # What the project found comes with its context for the next task.
        K.create_finding!(kb, "DM", "The survey covers the field"; by = bot)
        K.update_finding!(kb, "DM-F2"; status = "accepted", by = me)
        @test startswith(tools["next_task"]("DM"), "## What DM has found (read one with `finding`)\n\n- DM-F2 The survey covers the field\n" *
                                                    "- DM-F1 [contested: Only two papers.] The key papers agree\n\n---\n\n")
        @test tools["findings"]("DM"; status = "superseded") == "No findings in DM superseded."
        # Its library is counted by kind; only what people said matters is listed.
        for (key, title) in (("R1", "A data portal"), ("R2", "A news story"), ("R3", "A statistics yearbook"))
            K.put_resource!(kb, "zotero", K.Resource(; key, title, type = "dataset", projects = ["DM"]); read = false)
        end
        portal = K.resource_id("zotero", "R1")
        K.library_add!(kb, "DM", portal; why = "Where the rain records come from", by = me)
        ctx = tools["next_task"]("DM")
        @test occursin("## What DM works from\n\nIts library holds 3 resources", ctx) && occursin("`library(\"DM\")` lists them", ctx)
        @test occursin("- $portal A data portal: Where the rain records come from\n", ctx) && !occursin("A news story", ctx)
        @test occursin("- resource $portal (A data portal): Where the rain records come from", K.format_library(kb, "DM"))
    finally
        K._KB[] = nothing
        close(kb)
    end
end

@zset "approving gives the work to whoever planned it" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
        K.create_project!(kb, "Approvals"; key = "AP", by = me)
        plan = K.create_task!(kb, "AP", "Survey"; subtasks = ["Search", "Read"], by = bot)
        K.update_task!(kb, plan; status = "ready", by = me)
        @test all(t -> t.assignee == K.AGENT_ASSIGNEE, [K.task(kb, plan); K.task(kb, plan).subtasks_list])
        mine = K.create_task!(kb, "AP", "Think it over"; status = "proposed", by = me)
        K.update_task!(kb, mine; status = "ready", by = me)
        @test K.task(kb, mine).assignee == "rowan@example.org"       # by the account of whoever runs it
        given = K.create_task!(kb, "AP", "Already given"; by = bot)
        K.update_task!(kb, given; assignee = "Rowan", by = me)
        K.update_task!(kb, given; status = "ready", by = me)
        @test K.task(kb, given).assignee == "rowan@example.org"      # an assignee already set stays
    finally
        close(kb)
    end
end

@zset "findings" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    K.create_project!(kb, "Edge"; key = "ED", by = me)
    t = K.create_task!(kb, "ED", "Scan the reef crest"; by = me)
    add_papers!(kb, ["2609.00001"])
    # A claim with its evidence: a paper's passage, a computed result with where it came from, the task.
    f = K.create_finding!(kb, "ed", "RRE gives the rotation number in fewer transits";
                          body = "On the saved settling, \$\\omega\$ to 1e-7 within 70 transits.",
                          evidence = [(; kind = "paper", target = "2609.00001", excerpt = "converges faster", page = 4),
                                      Dict("kind" => "result", "target" => "media/$("a"^64)/omega.png",
                                           "detail" => Dict("notebook" => "rotation_rre.jl", "commit" => "abc123")),
                                      (; kind = "task", target = t)], by = bot)
    @test f == "ED-F1" && K.finding_parts("ed-f1") == ("ED", 1)
    x = K.finding(kb, f)
    @test x.status == "draft" && x.by_agent && [e.kind for e in x.evidence] == ["paper", "result", "task"]
    @test x.evidence[1].excerpt == "converges faster" && x.evidence[1].page == 4 && x.evidence[2].detail["commit"] == "abc123"
    @test x.evidence[3].target == t && x.versions == 0
    # Building on it, or contradicting it; nothing that does not exist.
    g = K.create_finding!(kb, "ED", "Classification needs a 1e-12 threshold"; by = me)
    @test g == "ED-F2"
    K.add_evidence!(kb, g; kind = "finding", target = "ed-f1", by = me)
    K.add_evidence!(kb, g; kind = "finding", target = f, relation = "contradicts", by = me)
    @test [(e.target, e.relation) for e in K.finding(kb, g).evidence] == [("ED-F1", "builds_on"), ("ED-F1", "contradicts")]
    @test_throws "not its own evidence" K.add_evidence!(kb, g; kind = "finding", target = g, by = me)
    @test_throws "No paper" K.add_evidence!(kb, g; kind = "paper", target = "2609.99999", by = me)
    @test_throws "No task" K.add_evidence!(kb, g; kind = "task", target = "ED-99", by = me)
    @test_throws "Only a finding is built on" K.add_evidence!(kb, g; kind = "paper", target = "2609.00001", relation = "builds_on", by = me)
    @test_throws "No finding ED-F9" K.finding(kb, "ED-F9")
    # Agents draft; people accept, contest, supersede. Every change keeps what it replaced.
    K.update_finding!(kb, f; claim = "RRE gives the rotation number in 10 to 30 times fewer transits", by = bot)
    @test_throws "Only a person accepts" K.update_finding!(kb, f; status = "accepted", by = bot)
    K.update_finding!(kb, f; status = "accepted", by = me)
    @test_throws "an agent changes only drafts" K.update_finding!(kb, f; body = "More", by = bot)
    @test_throws "an agent changes only drafts" K.remove_evidence!(kb, f, K.finding(kb, f).evidence[1].id; by = bot)
    @test_throws "an agent changes only drafts" K.add_evidence!(kb, f; kind = "paper", target = "2609.00001", relation = "contradicts", by = bot)
    @test [(v.claim, v.status, v.changed_by) for v in K.finding_versions(kb, f)] ==
          [("RRE gives the rotation number in fewer transits", "draft", "Claude for Rowan"),
           ("RRE gives the rotation number in 10 to 30 times fewer transits", "draft", "Rowan")]
    @test K.finding(kb, f).status == "accepted" && K.finding(kb, f).versions == 2
    @test_throws "A finding is" K.update_finding!(kb, f; status = "settled", by = me)
    # Comments, among its changes; a comment is corrected only by its writer, keeping what it said.
    c = K.comment_finding!(kb, f, "Does this hold at the reef crest?"; by = me)
    K.comment_finding!(kb, f, "Yes: see @ED-F2."; by = bot)
    @test_throws "Only Rowan corrects" K.edit_finding_comment!(kb, f, c, "Changed"; by = bot)
    K.edit_finding_comment!(kb, f, c, "Does this hold near the reef crest?"; by = me)
    gone = K.comment_finding!(kb, f, "Posted twice."; by = me)
    @test_throws "Only Rowan removes" K.remove_finding_comment!(kb, f, gone; by = bot)
    K.remove_finding_comment!(kb, f, gone; by = me)
    @test !any(a -> a.kind == "comment" && a.id == gone, K.finding_activity(kb, f))
    @test_throws "A comment needs text" K.comment_finding!(kb, f, "  "; by = me)
    act = K.finding_activity(kb, f)
    @test [a.kind for a in act] == ["created", "source", "source", "source", "revised", "status", "comment", "comment"]
    @test act[5].text == "revised the claim" && act[5].who == "Claude for Rowan" && act[6].text == "moved it from draft to accepted"
    @test (act[7].text, act[7].edited, act[8].by_agent) == ("Does this hold near the reef crest?", true, true)
    @test K.JSON.parse(K.scalar(kb, "SELECT earlier FROM finding_comments WHERE id = ?", (c,)))[1]["text"] == "Does this hold at the reef crest?"
    @test [x.ref for x in K.findings(kb; project = "ED", status = "accepted")] == [f] && length(K.findings(kb; project = "ED")) == 2
    # Contesting or superseding it takes a reason, kept while it has that status and in its versions.
    @test_throws "Say why it is contested" K.update_finding!(kb, f; status = "contested", by = me)
    @test_throws "Say what supersedes it" K.update_finding!(kb, f; status = "superseded", reason = " ", by = me)
    K.update_finding!(kb, f; status = "contested", reason = "The scan used too few lines.", by = me)
    x = K.finding(kb, f)
    @test (x.status, x.status_reason, x.status_by) == ("contested", "The scan used too few lines.", "Rowan")
    K.update_finding!(kb, f; body = "With more lines.", by = me)
    @test K.finding(kb, f).status_reason == "The scan used too few lines."
    K.update_finding!(kb, f; status = "accepted", by = me)
    @test K.finding(kb, f).status_reason == "" && K.finding_versions(kb, f)[end].status_reason == "The scan used too few lines."
    K.remove_evidence!(kb, f, K.finding(kb, f).evidence[2].id; by = me)
    @test [e.kind for e in K.finding(kb, f).evidence] == ["paper", "task"]
    # Referred to as @ED-F1 in text: linked when it exists, suggested by the picker, shown to agents as it is.
    @test [(r.kind, r.target) for r in K.at_references("Builds on @ed-f1, not @ED-12.")] == [("finding", "ED-F1"), ("task", "ED-12")]
    K.note_task!(kb, t, "Concluded in @ED-F1; see also @ED-F9."; by = me)
    @test ("finding", "ED-F1") in [(l.kind, l.target) for l in K.task(kb, t).links] && !any(l -> l.target == "ED-F9", K.task(kb, t).links)
    @test any(m -> m.kind == "finding" && m.target == "ED-F2", K.at_reference_matches(kb, "classif"))
    @test K.plain_at_references("@[the scan](finding:ed-f1)") == "@ED-F1"
    # Where a finding is used: the task it came from lists it, a finding lists those building on it.
    @test [(x.ref, x.status) for x in K.task(kb, t).findings] == [(f, "accepted")]
    @test [(u.ref, u.relation) for u in K.finding(kb, f).used_by] == [(g, "builds_on"), (g, "contradicts")]
    @test occursin("## Findings from it", K.format_task(K.task(kb, t)))
    @test K.ref_project("ed-f1") == "ED" && K.ref_project("ED-12") == "ED"
    # Its sources: its evidence, then what its text cites that is not evidence; code in the project's codebase.
    K.update_finding!(kb, g; body = "Against @ED-F1, using @arXiv:2609.00001 and @[the scan](notebook:notebooks/papers/2609-00001/scan.jl), " *
                                    "@code:src/scan.jl#classify and @[Rowan](person:rowan@example.test).", by = me)
    src = K.finding_sources(kb, g)
    @test [(x.kind, x.target, x.evidence > 0, x.cited) for x in src] ==
          [("finding", "ED-F1", true, true), ("finding", "ED-F1", true, true), ("paper", "2609.00001", false, true),
           ("notebook", "notebooks/papers/2609-00001/scan.jl", false, true), ("code", "src/scan.jl#classify", false, true)]
    @test src[4].label == "the scan" && src[1].label == K.finding(kb, f).claim
    @test_throws "has no codebase" K.add_evidence!(kb, g; kind = "code", target = "src/scan.jl", by = me)
    K.add_evidence!(kb, g; kind = "notebook", target = "notebooks/papers/2609-00001/scan.jl", detail = Dict("cell" => "widths"), by = me)
    @test count(x -> x.kind == "notebook", K.finding_sources(kb, g)) == 1
    # Started from a task: the task is its first evidence.
    h = K.create_finding!(kb, "ED", "Edge scans need finer grids"; task = t, by = bot)
    @test [(e.kind, e.target) for e in K.finding(kb, h).evidence] == [("task", t)]
    @test [x.ref for x in K.waiting(kb).findings] == [h]                 # agents' drafts wait to be accepted
    # Searched by their words (kept by the index as they change), by reference, and by meaning.
    none = (_, _) -> Tuple{Int,String}[]
    found = K.search_findings(kb, "rotation transits"; meaning = none)
    @test [x.ref for x in found] == [f] && occursin("\x01", only(found).snippet)
    @test first(K.search_findings(kb, "see ed-f2"; meaning = none)).ref == g
    @test isempty(K.search_findings(kb, "rotation"; projects = ("XX",), meaning = none))
    @test isempty(K.search_findings(kb, "rotation"; status = "draft", meaning = none))
    K.update_finding!(kb, h; claim = "Edge scans need finer meshes", by = bot)
    @test [x.ref for x in K.search_findings(kb, "meshes"; meaning = none)] == [h] && isempty(K.search_findings(kb, "grids"; meaning = none))
    @test [x.ref for x in K.search_findings(kb, "unrelated words"; meaning = (kb, _) -> [(K.finding_id(kb, h), "f:0")])] == [h]
    @test Set(keys(K.finding_documents(kb))) == Set("f:$(K.finding_id(kb, x))" for x in (f, g, h))
    # Archived: kept, but out of the lists and searches until restored. Only a person archives one.
    @test_throws "Only a person" K.archive_finding!(kb, f; by = bot)
    K.archive_finding!(kb, f; by = me)
    @test !(f in [x.ref for x in K.findings(kb; project = "ED")]) && [x.ref for x in K.findings(kb; project = "ED", archived = true)] == [f]
    @test isempty(K.search_findings(kb, "rotation transits"; meaning = none)) && K.finding(kb, f).archived_by == "Rowan"
    K.archive_finding!(kb, f; restore = true, by = me)
    @test f in [x.ref for x in K.findings(kb; project = "ED")] && K.finding(kb, f).archived_at == ""
    # Deleted: only a draft nothing else cites, by a person, with its links from tasks.
    @test_throws "not a draft" K.delete_finding!(kb, f; by = me)
    @test_throws "Only a person" K.delete_finding!(kb, h; by = bot)
    K.add_evidence!(kb, g; kind = "finding", target = h, by = me)
    @test_throws "ED-F2 cites ED-F3" K.delete_finding!(kb, h; by = me)
    K.remove_evidence!(kb, g, last(K.finding(kb, g).evidence).id; by = me)
    K.note_task!(kb, t, "See @ED-F3."; by = me)
    K.delete_finding!(kb, h; by = me)
    @test_throws "No finding ED-F3" K.finding(kb, h)
    @test !any(l -> l.target == h, K.task(kb, t).links) && isempty(K.search_findings(kb, "meshes"; meaning = none))
    @test_throws "No task" K.create_finding!(kb, "ED", "Nothing"; task = "ED-99", by = bot)
    # Evidence named by an @-reference, the `@` optional, a paper with its page; with a note on what it shows.
    @test K.evidence_source("@arXiv:2609.00001#p5") == (; kind = "paper", target = "2609.00001", page = 5)
    @test K.evidence_source("2609.00001") == (; kind = "paper", target = "2609.00001", page = 0)
    @test K.evidence_source("ED-1").kind == "task" && K.evidence_source("@ed-f1").kind == "finding"
    @test K.evidence_source("@code:src/edge.jl#scan").kind == "code"
    @test_throws "Name one source" K.evidence_source("@ED-1 and @ED-F1")
    n = K.create_finding!(kb, "ED", "The scan disagrees with one paper"; by = me)
    e = K.add_evidence!(kb, n; source = "@arXiv:2609.00001#p7", relation = "contradicts", note = "Its Fig. 2 *disagrees*.", by = me)
    ev = only(x for x in K.finding(kb, n).evidence if x.id == e)
    @test (ev.kind, ev.target, ev.page, ev.relation, ev.note) == ("paper", "2609.00001", 7, "contradicts", "Its Fig. 2 *disagrees*.")
    # A paper's page lists the findings resting on it, in the projects its viewer sees.
    on = K.paper_findings(kb, "2609.00001"; projects = Set(["ED"]))
    @test (last(on).ref, last(on).page, last(on).relation, last(on).note) == (n, 7, "contradicts", "Its Fig. 2 *disagrees*.")
    @test isempty(K.paper_findings(kb, "2609.00001"; projects = Set(["XX"])))
    # Evidence that changes marks its finding for a second look, with what changed: a paper's new version,
    # a notebook changed, a finding it builds on contested. A person says it still holds, or asks an agent
    # to re-check it.
    K.execute!(kb, "UPDATE papers SET version = 'v1' WHERE doc_id = '2609.00001'")
    let
        nb = "notebooks/edge/scan.jl"
        mkpath(dirname(K.content_path(kb.config, nb))); write(K.content_path(kb.config, nb), "x = 1\n")
        up = K.create_finding!(kb, "ED", "The edge is ergodic"; by = me)
        held = K.create_finding!(kb, "ED", "The scan holds"; by = me, evidence = [(; kind = "paper", target = "2609.00001"),
                                 (; kind = "notebook", target = nb), (; kind = "finding", target = up)])
        K.check_findings!(kb)
        @test isempty(K.finding(kb, held).recheck)
        K.execute!(kb, "UPDATE papers SET version = 'v2' WHERE doc_id = '2609.00001'")
        write(K.content_path(kb.config, nb), "x = 2\n")
        K.update_finding!(kb, up; status = "accepted", by = me)
        K.update_finding!(kb, up; status = "contested", reason = "A counterexample.", by = me)
        K.check_findings!(kb)
        @test K.finding(kb, held).recheck == ["arXiv:2609.00001 has a new version, v2 (it was v1)", "$nb changed", "$up is contested"]
        @test held in [f.ref for f in K.waiting(kb).findings]
        t = K.task(kb, K.recheck_task!(kb, held; by = me))
        @test t.status == "ready" && t.assignee == "agent:Claude" && occursin("has a new version, v2", t.body)
        @test_throws "Only a person" K.keep_finding!(kb, held; by = bot)
        K.keep_finding!(kb, held; by = me)
        K.check_findings!(kb)
        @test isempty(K.finding(kb, held).recheck) && !(held in [f.ref for f in K.waiting(kb).findings])
        @test_throws "has not changed" K.recheck_task!(kb, held; by = me)
    end
    # A project's deletion takes its findings with it.
    K.delete_project!(kb, "ED")
    @test isempty(K.findings(kb)) && isempty(K.search_findings(kb, "rotation"; meaning = none))
end

@zset "a finding citing a record" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        ada = K.person("Ada")
        K.create_project!(kb, "Pumps"; key = "PU", owner = nothing, by = ada)
        meeting(text) = (; key = "pump-test", title = "Pump test review", date = "2026-10-02", people = ["Ada", "Rowan"],
                           sections = ["Results" => text], projects = ["PU"])
        id, _ = put_record!(kb, "notes", meeting("Rowan reported the pump held three bar."); read = false)
        # A record is cited by its id, as evidence or in the text, and its version is its content's hash.
        @test only(K.at_references("As @$id said.")) == (; kind = "record", target = id, label = id)
        @test K.evidence_source("@$id") == (; kind = "record", target = id, page = 0)
        @test K.plain_at_references("See @[the review](record:$id).") == "See @$id (the review)."
        ref = K.create_finding!(kb, "PU", "The pump holds three bar"; body = "As reported in @$id.", by = ada,
                                evidence = [(; kind = "record", target = id, excerpt = "the pump held three bar")])
        f = K.finding(kb, ref)
        @test only(f.evidence).kind == "record"
        @test K.scalar(kb, "SELECT basis FROM finding_evidence") == K.record_row(kb, id).content_sha
        src = only(K.finding_sources(kb, ref))
        @test src.kind == "record" && src.label == "Pump test review, 2 October 2026" && src.cited
        @test only(K.paper_findings(kb, id; projects = ["PU"])).ref == ref
        @test only(K.findings_citing(kb, "record", id)).ref == ref
        # Named as a document, a record is still a record.
        K.add_evidence!(kb, ref; kind = "paper", target = id, note = "again", by = ada)
        @test all(e -> e.kind == "record", K.finding(kb, ref).evidence)
        @test_throws "No record rec-notes-none" K.add_evidence!(kb, ref; source = "@rec-notes-none", by = ada)
        # The picker offers the records the person may see.
        @test any(m -> m.kind == "record" && m.target == id, K.at_reference_matches(kb, "pump"))
        # Changed or gone, the finding is marked for a second look.
        put_record!(kb, "notes", meeting("Rowan reported the pump held two bar."); read = false)
        K.check_findings!(kb)
        @test K.finding(kb, ref).recheck == ["$id changed"]
        delete_record!(kb, id)
        K.check_findings!(kb)
        @test K.finding(kb, ref).recheck == ["$id is gone"]
    finally
        close(kb)
    end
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

@zset "attached files" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me = K.person("Rowan")
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]
    m = K.add_media!(kb, png, "../My Plot (final).png"; by = "Rowan")
    @test m.name == "My-Plot-final-.png" || m.name == "My-Plot-final.png"
    @test m.type == "image/png" && m.size == length(png) && m.address == "media/$(m.hash)/$(m.name)"
    @test isfile(K.media_path(kb.config, m.hash))
    @test K.add_media!(kb, png, "again.png"; by = "Bea").hash == m.hash && K.media_file(kb, m.hash).added_by == "Rowan"   # kept once
    @test_throws "empty" K.add_media!(kb, UInt8[], "x.png"; by = "Rowan")
    @test K.media_type("run.jl") == "text/plain; charset=utf-8" && K.media_type("clip.MP4") == "video/mp4" && K.media_type("x.bin") == "application/octet-stream"
    @test K.media_name("") == "file" && K.media_name("a/b\\c d.txt") == "c-d.txt"
    # Served with its type, kept for good, and pages run sandboxed; what a browser does not show, as a download.
    r = K.media_response(kb, m.hash, m.name)
    @test r.status == 200 && K.HTTP.header(r, "Content-Type") == "image/png" && occursin("immutable", K.HTTP.header(r, "Cache-Control")) && r.body == png
    page = K.add_media!(kb, Vector{UInt8}("<script>alert(1)</script>"), "page.html"; by = "Rowan")
    @test K.HTTP.header(K.media_response(kb, page.hash, page.name), "Content-Security-Policy") == "sandbox"
    blob = K.add_media!(kb, UInt8[1, 2, 3], "data.bin"; by = "Rowan")
    @test startswith(K.HTTP.header(K.media_response(kb, blob.hash, blob.name), "Content-Disposition"), "attachment")
    @test K.media_response(kb, "nope", "x").status == 404 && K.media_response(kb, "0"^64, "x").status == 404
    # Through the API: the bytes as the body, the name a parameter.
    up = K.handle(kb, K.HTTP.Request("POST", "/api/media?name=notes.txt", ["Content-Type" => "text/plain"], "Some notes."))
    got = K.JSON.parse(String(up.body))
    @test up.status == 200 && got["type"] == "text/plain; charset=utf-8" && startswith(got["address"], "media/")
    back = K.handle(kb, K.HTTP.Request("GET", "/api/" * got["address"]))
    @test back.status == 200 && String(back.body) == "Some notes."
    download = K.handle(kb, K.HTTP.Request("GET", "/api/" * got["address"] * "?download=1"))
    @test download.status == 200 && String(download.body) == "Some notes."
    @test K.HTTP.header(download, "Content-Disposition") == "attachment; filename=\"notes.txt\""
    # Swept when nothing refers to it any more, after a grace period.
    K.create_project!(kb, "Media"; key = "MD", by = me)
    K.create_task!(kb, "MD", "Plot"; body = "The plot: ![plot]($(m.address))", by = me)
    later = K.Dates.now(K.Dates.UTC) + K.Dates.Day(8)
    @test K.media_in_use(kb) == Set([m.hash])
    # A finding's figure, and a result it rests on, are in use too.
    f = K.create_finding!(kb, "MD", "The page renders"; body = "See ![page]($(page.address))", by = me)
    K.add_evidence!(kb, f; kind = "result", target = got["address"], by = me)
    @test K.media_in_use(kb) == Set([m.hash, page.hash, got["address"][7:70]])
    @test K.sweep_media!(kb; now = K.Dates.now(K.Dates.UTC)) == 0                         # all still within the grace period
    @test K.sweep_media!(kb; now = later) == 1 && K.media_file(kb, m.hash) !== nothing && K.media_file(kb, blob.hash) === nothing
    @test !isfile(K.media_path(kb.config, blob.hash))
    # A file a comment on a finding shows is in use too.
    noted = K.add_media!(kb, Vector{UInt8}("A fit."), "fit.txt"; by = "Rowan")
    K.comment_finding!(kb, f, "The fit: [fit]($(noted.address))"; by = me)
    @test noted.hash in K.media_in_use(kb)
    big = K.Config(; data_dir = kb.config.data_dir, media_max_mb = 0)
    @test_throws "at most 0 MB" K.add_media!(K.KB(big, kb.db, kb.lock), UInt8[1], "x.png"; by = "Rowan")
    # With a backup: the files attached before it are caught up, each new one is copied as it is
    # attached, a file lost from disk comes back from it, and a swept file's copy goes too.
    dir = mktempdir()
    bk = K.KB(K.with_config(kb.config; media_backup = K.StoreConfig(; store = "dir:$dir")), kb.db, kb.lock)
    store = K.DirStore(dir)
    @test K.sync_media_backup!(bk) == (; uploaded = 4, restored = 0, lost = 0)
    @test K.sync_media_backup!(bk) == (; uploaded = 0, restored = 0, lost = 0)
    fresh = K.add_media!(bk, Vector{UInt8}("fresh"), "fresh.txt"; by = "Rowan")
    t0 = time()
    while !K.has_object(store, K.media_key(fresh.hash)) && time() - t0 < 10
        sleep(0.05)
    end
    @test K.has_object(store, K.media_key(fresh.hash))
    rm(K.media_path(bk.config, m.hash))
    r = K.media_response(bk, m.hash, m.name)                                            # restored as it is served
    @test r.status == 200 && r.body == png && isfile(K.media_path(bk.config, m.hash))
    rm(K.media_path(bk.config, page.hash))
    @test K.sync_media_backup!(bk) == (; uploaded = 0, restored = 1, lost = 0) && isfile(K.media_path(bk.config, page.hash))
    # A copy that does not match its hash is not taken.
    write(joinpath(dir, K.media_key(page.hash)), "changed")
    rm(K.media_path(bk.config, page.hash))
    @test !K.restore_media!(bk, page.hash) && K.sync_media_backup!(bk).lost == 1
    @test K.sweep_media!(bk; now = later) == 1 && !K.has_object(store, K.media_key(fresh.hash))
    @test K.has_object(store, K.media_key(m.hash))                                     # in use, so kept
    # Configured as [media.backup], in the form [dataset] names its store.
    cfg = joinpath(mktempdir(), "config.toml")
    write(cfg, "data_dir = \"$(kb.config.data_dir)\"\n[media.backup]\nstore = \"s3\"\nendpoint = \"https://r2.example\"\nbucket = \"kb-files\"\ncredentials = \"~/keys/files\"\n")
    c = K.load_config(cfg)
    @test c.media_backup.bucket == "kb-files" && c.media_backup.credentials == joinpath(homedir(), "keys/files")
    @test_throws "[media.backup] credentials" K.media_backup(c)
    # Files and folders named relative to the config are in its folder, wherever it is started from.
    home = mktempdir()
    rel = joinpath(home, "kb.toml")
    write(rel, "data_dir = \"data\"\nbase_set = \"base.zip\"\n[dataset]\nrole = \"none\"\nstore = \"dir:dataset\"\n" *
               "[media.backup]\nstore = \"dir:backup\"\n[shared.github_app]\nclient_id = \"Iv1\"\nprivate_key = \"app.pem\"\n")
    rc = cd(() -> K.load_config(rel), mktempdir())
    @test rc.data_dir == joinpath(home, "data") && rc.base_set == joinpath(home, "base.zip")
    @test rc.dataset.store == "dir:" * joinpath(home, "dataset") && rc.media_backup.store == "dir:" * joinpath(home, "backup")
    @test rc.shared.github_app.private_key == joinpath(home, "app.pem")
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

@zset "files kept on a project" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        by = K.person("Rowan")
        K.create_project!(kb, "Corals"; key = "CO", by)
        K.create_project!(kb, "Tides"; key = "TI", by)
        task = K.create_task!(kb, "CO", "Survey"; by)
        upload(ref, project, name, bytes; post = true) = K.receive_upload!(kb,
            K.upload_link!(ref, project; name, by, post), Vector{UInt8}(bytes))
        m = upload("CO", "CO", "survey.md", "# Survey")
        @test m.note == 0
        upload("CO", "CO", "survey.md", "# Survey"; post = false)
        t = upload(task, "CO", "task.txt", "Task attachment")
        @test t.note > 0
        # An editor's upload is staged until referenced. Neither it nor the task attachment
        # is an explicit file on the project board.
        staged = K.add_media!(kb, UInt8[1], "draft.txt"; by = by.name, project = "CO")
        board = K.handle(kb, K.HTTP.Request("GET", "/api/projects/CO"))
        @test board.status == 200 && only(K.JSON.parse(String(board.body))["files"])["address"] == m.address
        @test isempty(K.project_files(kb, "TI"))
        outsider = K.Caller(nothing, "Other", "", Set(["tasks.view"]), :token, nothing, Set(["TI"]))
        @test K.handle(kb, K.HTTP.Request("GET", "/api/projects/CO"), outsider).status in (403, 404)
        pin(key, address) = K.handle(kb, K.HTTP.Request("POST", "/api/projects/$key/files", [], K.JSON.json((; address))))
        @test pin("TI", t.address).status == 404
        @test pin("CO", t.address).status == 200 && length(K.project_files(kb, "CO")) == 2
        @test pin("CO", t.address).status == 200 && length(K.project_files(kb, "CO")) == 2
        # The web upload uses the same retention rule. Identical bytes in two projects can have different names.
        kept = K.handle(kb, K.HTTP.Request("POST", "/api/media?project=TI&name=tides.md&keep=1", [], "# Survey"))
        @test kept.status == 200 && only(K.project_files(kb, "TI")).name == "tides.md"
        later = K.Dates.now(K.Dates.UTC) + K.Dates.Day(8)
        @test K.sweep_media!(kb; now = later) == 1 && K.media_file(kb, staged.hash) === nothing
        @test isfile(K.media_path(kb.config, m.hash)) && isfile(K.media_path(kb.config, t.hash))
        K.delete_project!(kb, "CO")
        K.sweep_media!(kb; now = later)
        @test K.media_file(kb, m.hash) !== nothing
        K.delete_project!(kb, "TI")
        K.sweep_media!(kb; now = later)
        @test K.media_file(kb, m.hash) === nothing
    finally
        close(kb)
    end
end

@zset "project files" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    send(uid, method, target, body = UInt8[]) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"], body), as(uid));
                                                 (r.status, String(r.body)))
    post(uid, target, d) = send(uid, "POST", target, Vector{UInt8}(JSON.json(d)))
    boss, ada, bea = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Curator"]), account("bea@x.org", ["Curator"])
    @test first(post(ada, "/api/projects", Dict("name" => "Ada's", "key" => "AA"))) == 200
    @test first(post(bea, "/api/projects", Dict("name" => "Bea's", "key" => "BB"))) == 200
    # A file attached in a project is that project's: its members have it, and to anyone else it is no file.
    status, body = send(ada, "POST", "/api/media?name=scan.png&project=AA", UInt8[1, 2, 3])
    address = JSON.parse(body)["address"]
    fetched(uid) = first(send(uid, "GET", "/api/" * address))
    @test status == 200 && fetched(ada) == 200 && fetched(boss) == 200 && fetched(bea) == 404
    @test first(send(bea, "POST", "/api/media?name=x.png&project=AA", UInt8[4])) == 404       # nor attached in it by others
    # Text in another project can't use it, unless its writer has the file: then it is that project's too.
    @test first(post(bea, "/api/tasks", Dict("project" => "BB", "title" => "Look", "body" => "![scan]($address)"))) == 403
    K.set_member!(kb, "BB", "ada@x.org", "contributor"; by = "bea@x.org")
    @test first(post(ada, "/api/tasks", Dict("project" => "BB", "title" => "Look", "body" => "![scan]($address)"))) == 200
    @test fetched(bea) == 200
    # A file attached in no project is its uploader's until text in a project uses it.
    _, loose = send(ada, "POST", "/api/media?name=draft.png", UInt8[9, 9])
    loose = JSON.parse(loose)["address"]
    @test first(send(ada, "GET", "/api/" * loose)) == 200 && first(send(bea, "GET", "/api/" * loose)) == 404
    # A paper's page shows the libraries of the projects the reader sees that hold it.
    add_papers!(kb, ["2609.00001"])
    @test first(post(bea, "/api/projects/AA/library", Dict("source" => "@[2609.00001](paper:2609.00001)"))) == 404
    status, body = post(ada, "/api/projects/AA/library", Dict("source" => "@[2609.00001](paper:2609.00001)", "why" => "Its method."))
    @test status == 200 && only(JSON.parse(body))["status"] == "kept"
    holding(uid) = Dict(p["key"] => p["library"] for p in JSON.parse(last(send(uid, "GET", "/api/projects?kind=paper&target=2609.00001")))["projects"])
    @test holding(ada)["AA"]["why"] == "Its method." && holding(ada)["BB"] === nothing
    @test !haskey(holding(bea), "AA")
    close(kb)
end

@zset "uploading a file from another machine" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config())
    rowan, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    K.create_project!(kb, "Edge"; key = "ED", by = rowan)
    t = K.create_task!(kb, "ED", "Plot the tide gauges"; by = rowan)
    put(token, bytes) = (r = K.respond_service(kb, HTTP.Request("PUT", "/api/media/upload/$token", [], bytes); shared = true);
                         (r.status, String(r.body)))
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3]
    address = "media/$(bytes2hex(K.sha256(png)))/fig.png"
    # The link takes the file once, with no other credential, and answers with what to write.
    token = K.upload_link!(t, "ED"; name = "fig.png", caption = "The tide gauge", by = bot)
    status, said = put(token, png)
    @test status == 200 && occursin(address, said) && occursin("![The tide gauge]($address)", said)
    @test last(K.task(kb, t).activity).text == "The tide gauge\n\n![The tide gauge]($address)" && last(K.task(kb, t).activity).who == bot.name
    @test first(put(token, png)) == 404                                                        # used
    # For a finding, kept as the project's, not posted; the same bytes are kept once.
    status, said = put(K.upload_link!("ED-F1", "ED"; name = "fig.png", by = bot), png)
    @test status == 200 && occursin(address, said) && !occursin("Posted", said)
    @test K.scalar(kb, "SELECT count(*) FROM media") == 1
    # A link expires; a file of a type not kept here is refused when the link is asked for.
    late = K.upload_link!(t, "ED"; name = "data.csv", by = bot)
    lock(K.UPLOADS_LOCK) do
        u = K.UPLOADS[late]
        K.UPLOADS[late] = K.Upload(u.by, u.user, u.ref, u.project, u.name, u.caption, u.post, K.now(K.UTC) - K.Minute(1))
    end
    @test first(put(late, UInt8[1])) == 410
    @test_throws "a file here is one of" K.upload_link!(t, "ED"; name = "tool.exe", by = bot)
    @test K.respond_service(kb, HTTP.Request("GET", "/api/media/upload/$token"); shared = true).status == 405
    close(kb)
end

@zset "questions between people" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, name) = (uid = K.sign_in!(kb, sh, "Campus", email; email, name, verified = true); K.set_roles!(kb, uid, ["Curator"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    ada, bea, cy = account("ada@x.org", "Ada"), account("bea@x.org", "Bea"), account("cy@x.org", "Cy")
    call(ada, "POST", "/api/projects", Dict("name" => "Pumps", "key" => "PU"))
    K.set_member!(kb, "PU", "bea@x.org", "contributor")
    K.set_member!(kb, "PU", "cy@x.org", "viewer")
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Test the seals"))
    call(ada, "POST", "/api/tasks/PU-1", Dict("assignee" => "bea@x.org"))
    note(uid, body) = call(uid, "POST", "/api/tasks/PU-1/notes", body)
    asked(uid) = [(q["ref"], q["question"], q["asker"]) for q in call(uid, "GET", "/api/tasks/waiting")[2]["questions"]]
    last_note() = K.task(kb, "PU-1").activity[end]
    # A person asks another by email or name; it waits on them alone, labelled with their name.
    @test note(ada, Dict("kind" => "question", "text" => "Which gasket?", "to" => "Bea"))[1] == 200
    q = last_note()
    @test (q.to_whom, q.to_person, q.to_label, q.by_person, q.state) == ("person", "bea@x.org", "Bea", "ada@x.org", "open")
    @test asked(bea) == [("PU-1", "Which gasket?", "Ada")] && isempty(asked(ada)) && isempty(asked(cy))
    # Ada's question waits on Bea, and Ada sees it among hers waiting for an answer.
    waits_on_others(uid) = [(q["question"], q["to_whom"], q["to_person"]) for q in call(uid, "GET", "/api/tasks/waiting")[2]["asked"]]
    @test waits_on_others(ada) == [("Which gasket?", "person", "bea@x.org")] && isempty(waits_on_others(bea))
    @test note(ada, Dict("kind" => "question", "text" => "Who?", "to" => "nobody@x.org"))[1] == 400
    # Asked back, the question goes to whoever asked; answered, the first waits on Bea again.
    note(bea, Dict("kind" => "question", "text" => "For the inlet or the outlet?", "reply_to" => q.id))
    back = last_note()
    @test (back.to_whom, back.to_person) == ("person", "ada@x.org") && isempty(asked(bea))
    @test asked(ada) == [("PU-1", "For the inlet or the outlet?", "Bea")]
    note(ada, Dict("text" => "The inlet.", "reply_to" => back.id))
    @test asked(bea) == [("PU-1", "Which gasket?", "Ada")] && isempty(asked(ada))
    note(bea, Dict("text" => "The neoprene one.", "reply_to" => q.id))
    @test isempty(asked(bea)) && !any(x -> x[1] == "Which gasket?", waits_on_others(ada))
    answered = call(ada, "GET", "/api/tasks/waiting")[2]["answered"]
    @test [(a["question"], a["answer"], a["answerer"]) for a in answered] == [("Which gasket?", "The neoprene one.", "Bea")]
    # Each names its question's note and its answer's, for the board to open the task at them.
    @test only(answered)["note"] == q.id &&
          only(e for e in K.task(kb, "PU-1").activity if e.id == only(answered)["answer_note"]).text == "The neoprene one."
    # An agent's question goes to the assignee; asked back about a person's question, to that person.
    bot = K.agent("Claude for Ada"; id = "ada@x.org")
    K.note_task!(kb, "PU-1", "Shall I order spares?"; kind = "question", by = bot)
    spares = last_note()
    @test spares.to_person == "bea@x.org" && spares.by_person == "ada@x.org"
    # Asked back, an agent's question goes to the person it works for, who sees the answer too.
    note(bea, Dict("kind" => "question", "text" => "How many?", "reply_to" => spares.id))
    @test (last_note().to_whom, last_note().to_person) == ("person", "ada@x.org") && ("PU-1", "How many?", "Bea") in asked(ada)
    note(ada, Dict("text" => "Two of each.", "reply_to" => last_note().id))
    note(bea, Dict("text" => "Yes, order them.", "reply_to" => spares.id))
    @test ("Shall I order spares?", "Yes, order them.") in [(a["question"], a["answer"]) for a in call(ada, "GET", "/api/tasks/waiting")[2]["answered"]]
    @test call(cy, "POST", "/api/tasks/PU-1/notes", Dict("kind" => "question", "text" => "Can I watch?"))[1] == 403   # a viewer may not
    asked_ada = K.note_task!(kb, "PU-1", "What pressure?"; kind = "question", by = K.person("Ada"; id = "ada@x.org"))
    K.note_task!(kb, "PU-1", "In bar or psi?"; kind = "question", by = bot, reply_to = asked_ada)
    @test last_note().to_person == "ada@x.org"
    # A question to anyone waits on those who may contribute, but not on whoever asked it.
    note(ada, Dict("kind" => "question", "text" => "Anyone free Friday?", "to" => "anyone"))
    @test ("PU-1", "Anyone free Friday?", "Ada") in asked(bea) && !any(x -> x[2] == "Anyone free Friday?", asked(ada))
    @test !any(x -> x[2] == "Anyone free Friday?", asked(cy))
    # Marked resolved, it waits on no one.
    friday = last_note().id
    @test call(bea, "POST", "/api/tasks/PU-1/resolve", Dict("note" => friday))[1] == 200
    @test !any(x -> x[2] == "Anyone free Friday?", asked(bea))
    # A task in review concerns whoever it is assigned to or made it, not everyone who sees it.
    call(bea, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Fit the seals"))
    call(bea, "POST", "/api/tasks/PU-2", Dict("status" => "review"))
    concerned(uid) = Dict(t["ref"] => t["concerns"] for t in call(uid, "GET", "/api/tasks/waiting")[2]["review"])
    @test concerned(bea)["PU-2"] && !concerned(ada)["PU-2"] && !concerned(cy)["PU-2"]
    close(kb)
end

@zset "notifications of what waits on people" begin
    HTTP, JSON = K.HTTP, K.JSON
    # Web Push's encryption, against RFC 8291's example.
    u = K.unb64url
    sender = K.private_key(u("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"),
                           u("BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"))
    @test K.push_encrypt(u("V2hlbiBJIGdyb3cgdXAsIEkgd2FudCB0byBiZSBhIHdhdGVybWVsb24"),
                         u("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"),
                         u("BTBZMqHH6r4Tts7J_aSIgg"); sender, salt = u("DGv6ra1nlYgDCS1FRnbzlw")) ==
          u("DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN")
    # The VAPID header: a JWT for the push service's origin, signed with the service's key.
    key = K.p256_key()
    h = K.vapid(key, "https://fcm.googleapis.com/fcm/send/abc"; subject = "mailto:zemi@localhost", at = 1000)
    m = match(r"^vapid t=([^.]+)\.([^.]+)\.([^,]+), k=(.+)$", h)
    @test JSON.parse(String(u(m[2]))) == Dict("aud" => "https://fcm.googleapis.com", "exp" => 1000 + 12 * 3600, "sub" => "mailto:zemi@localhost")
    @test u(m[4]) == K.public_point(key)
    # The contact the push services are given: the group's, where the service has no https address.
    @test K.push_subject(K.Config(; contact = "ops@example.org")) == "mailto:ops@example.org"
    der(v) = (v = v[findfirst(!=(0x00), v):end]; v[1] >= 0x80 ? [0x02; UInt8(length(v) + 1); 0x00; v] : [0x02; UInt8(length(v)); v])
    raw = u(m[3])
    sig = (b = [der(raw[1:32]); der(raw[33:64])]; [0x30; UInt8(length(b)); b])
    signed = Vector{UInt8}("$(m[1]).$(m[2])")
    md = ccall((:EVP_MD_CTX_new, K.libcrypto), Ptr{Cvoid}, ())
    pub = K.public_key(K.public_point(key))
    @test ccall((:EVP_DigestVerifyInit, K.libcrypto), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                md, C_NULL, ccall((:EVP_sha256, K.libcrypto), Ptr{Cvoid}, ()), C_NULL, pub.ptr) == 1
    @test ccall((:EVP_DigestVerify, K.libcrypto), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t),
                md, sig, length(sig), signed, length(signed)) == 1
    ccall((:EVP_MD_CTX_free, K.libcrypto), Cvoid, (Ptr{Cvoid},), md)
    # Only a known push service's address is sent to.
    @test K.push_endpoint_problem("https://web.push.apple.com/abc") === nothing
    @test K.push_endpoint_problem("http://fcm.googleapis.com/x") == "not https"
    @test K.push_endpoint_problem("https://127.0.0.1:6333/collections") !== nothing

    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, name) = (uid = K.sign_in!(kb, sh, "Campus", email; email, name, verified = true); K.set_roles!(kb, uid, ["Curator"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    ada, bea, cy = account("ada@x.org", "Ada"), account("bea@x.org", "Bea"), account("cy@x.org", "Cy")
    call(ada, "POST", "/api/projects", Dict("name" => "Pumps", "key" => "PU"))
    K.set_member!(kb, "PU", "bea@x.org", "contributor")
    K.set_member!(kb, "PU", "cy@x.org", "contributor")
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Test the seals"))

    # A browser's subscription, as it hands it over.
    device(name) = Dict("endpoint" => "https://fcm.googleapis.com/fcm/send/$name", "label" => "Chrome on Mac",
                        "keys" => Dict("p256dh" => K.b64url(K.public_point(K.p256_key())), "auth" => K.b64url(rand(UInt8, 16))))
    @test call(bea, "POST", "/api/push/devices", device("bea"))[1] == 200
    @test call(ada, "POST", "/api/push/devices", device("ada"))[1] == 200
    @test call(cy, "POST", "/api/push/devices", merge(device("cy"), Dict("endpoint" => "https://example.org/push")))[1] == 400
    settings = call(bea, "GET", "/api/push")[2]
    @test K.unb64url(settings["key"]) == K.public_point(K.push_key(kb.config)) && length(settings["devices"]) == 1
    @test settings["sections"] == ["proposed", "questions", "answered", "review", "mine"]

    sent = Tuple{String,Dict}[]
    status = Ref(201)
    send(c, d, payload) = (push!(sent, (d.endpoint, JSON.parse(payload))); status[])
    to(name) = [m for (e, m) in sent if endswith(e, "/$name")]
    t0 = time()
    round(dt) = K.notify_round!(kb; at = t0 + dt, send)
    # The first look notes what already waits; nothing is sent of it.
    round(0)
    @test isempty(sent)
    # What newly waits is held a minute, then sent as one notification.
    call(ada, "POST", "/api/tasks/PU-1", Dict("assignee" => "bea@x.org"))
    call(ada, "POST", "/api/tasks/PU-1/notes", Dict("kind" => "question", "text" => "Which gasket?", "to" => "Bea"))
    round(1)
    @test isempty(sent)
    round(70)
    @test length(to("bea")) == 1 && isempty(to("ada"))
    n = only(to("bea"))
    @test n["title"] == "2 things wait on you" && occursin("PU-1 assigned to you", n["body"]) && occursin("Ada: Which gasket?", n["body"])
    question = only(e.id for e in K.task(kb, "PU-1").activity if e.kind == "question")
    @test call(ada, "POST", "/api/tasks/PU-1/notes/$question", Dict("text" => "Which gasket size?"))[1] == 200
    round(71); round(140)
    @test length(to("bea")) == 1                                   # editing the question does not notify Bea again
    # One thing alone says what it is, and opens its task.
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Order spares", "assignee" => "bea@x.org"))
    round(200); round(270)
    @test to("bea")[end]["title"] == "Assigned to you · PU-2" && to("bea")[end]["body"] == "Order spares" &&
          to("bea")[end]["url"] == "/projects#PU-2"
    # A question, or an answer, opens its task at the question.
    @test K.notification(kb.config, [Dict("section" => "questions", "key" => "questions:41", "ref" => "PU-1", "text" => "Which gasket?")])["url"] ==
          "/projects#PU-1/41"
    # What they did themselves is not pushed to them.
    call(bea, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Clean the filter", "assignee" => "bea@x.org"))
    round(300); round(370)
    @test length(to("bea")) == 2
    # Nor anything while they have a board in view: the board shows it.
    K.board_seen!(as(bea); at = t0 + 400)
    call(ada, "POST", "/api/tasks/PU-1/notes", Dict("kind" => "question", "text" => "Which pressure?", "to" => "Bea"))
    round(401); round(500)
    @test length(to("bea")) == 2
    # A board they stop looking at stops counting at once.
    K.board_seen!(as(bea))
    @test K.board_in_view(bea)
    @test call(bea, "POST", "/api/tasks/away")[1] == 200
    @test !K.board_in_view(bea)
    # Only the parts of Waiting on you they chose.
    @test call(bea, "POST", "/api/push/sections", Dict("sections" => ["answered"]))[1] == 200
    @test call(bea, "POST", "/api/push/sections", Dict("sections" => ["everything"]))[1] == 400
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Check the valves", "assignee" => "bea@x.org"))
    round(600); round(670)
    @test length(to("bea")) == 2
    # Work to review goes to whom it concerns: Ada made the task; Cy, also on the project, is not told.
    call(cy, "POST", "/api/push/devices", device("cy"))
    round(700)
    call(bea, "POST", "/api/tasks/PU-1", Dict("status" => "review"))
    round(701); round(770)
    @test to("ada")[end]["title"] == "To review · PU-1" && isempty(to("cy"))
    # The first notification goes to the device just turned on, not to the person's others.
    call(ada, "POST", "/api/push/devices", device("ada-phone"))
    before = length(sent)
    @test K.push_to_person!(kb, ada, Dict("title" => "On"); send, endpoint = "https://fcm.googleapis.com/fcm/send/ada-phone") == 1
    @test length(sent) == before + 1 && endswith(last(sent)[1], "/ada-phone")
    # A device its push service says is gone is dropped.
    status[] = 410
    @test K.push_to_person!(kb, ada, Dict("title" => "On"); send) == 0
    @test isempty(call(ada, "GET", "/api/push")[2]["devices"])
    @test call(ada, "POST", "/api/push/test", Dict("endpoint" => "https://fcm.googleapis.com/fcm/send/ada"))[2]["sent"] == 0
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
