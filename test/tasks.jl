# Tasks: proposed, approved and taken; nested, ordered, blocked, archived and declined; sent back.
# Each testset is a statement of the file (see runtests.jl).

@zset "an agent's plan waits in Proposed, its steps with it, until a person approves it" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Demo"; key = "DM", by = me)
    K.create_milestone!(kb, "DM", "First"; due = "2026-11-01")
    ref = K.create_task!(kb, "DM", "Plan the work"; body = "1. a\n2. b", milestone = "First", subtasks = ["Step one", "Step two"], status = "ready", by = bot)
    @test ref == "DM-1" && all(t -> t.status == "proposed", K.tasks(kb; project = "DM"))
    @test_throws ErrorException K.update_task!(kb, ref; status = "in_progress", by = bot)
    K.update_task!(kb, "dm-1"; status = "ready", by = me)
    @test [(t.ref, t.status) for t in K.tasks(kb; project = "DM")] == [("DM-1", "ready"), ("DM-2", "ready"), ("DM-3", "ready")]
    K.update_task!(kb, "DM-1"; status = "in_progress", by = bot)                # approved: the agent moves it along
    @test_throws ErrorException K.update_task!(kb, "DM-1"; status = "proposed", by = bot)
    close(kb)
end

@zset "a person's task starts where they put it, ordered within its column, blocked, noted and linked" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Demo"; key = "DM", by = me)
    K.create_milestone!(kb, "DM", "First"; due = "2026-11-01")
    plan, one, two = started_plan!(kb, "DM", me, bot; milestone = "First")
    reading = K.create_task!(kb, "DM", "Read the papers"; by = me)
    writing = K.create_task!(kb, "DM", "Write it up"; by = me)
    K.update_task!(kb, writing; before = reading, by = me)
    @test [t.ref for t in K.tasks(kb; project = "DM", status = "backlog", top = true)] == [writing, reading]
    K.update_task!(kb, reading; blocked = "Waiting for the PDFs", by = me)
    K.link_task!(kb, one, "blocks", lowercase(plan); by = bot)
    K.link_task!(kb, plan, "paper", "2402.00785"; by = bot)
    @test_throws K.Refusal K.link_task!(kb, plan, "task", "DM-99"; by = bot)
    K.note_task!(kb, plan, "Started on step one"; kind = "progress", by = bot)
    K.update_task!(kb, one; status = "done", by = bot)
    t = K.task(kb, plan)
    @test t.status == "in_progress" && (t.subtasks, t.subtasks_done) == (2, 1) && t.blocked_by == [one] && t.milestone == "First"
    @test [(a.who, a.kind) for a in t.activity] == [("Claude for Rowan", "created"), ("Rowan", "status"), ("Rowan", "edit"),   # approved: given to the agents
                                                   ("Claude for Rowan", "status"), ("Claude for Rowan", "link"), ("Claude for Rowan", "progress")]
    @test K.task(kb, reading).blocked == "Waiting for the PDFs"
    @test Base.structdiff(only(K.milestones(kb, "DM")), (; created_at = "")) ==
          (; name = "First", description = "", start = "", due = "2026-11-01", closed = false, closed_at = "", done = 0, total = 1, active = false)
    @test [p.open for p in K.projects(kb) if p.key == "DM"] == [3]                 # subtasks are not counted
    close(kb)
end

@zset "approving a plan approves the tasks under it at every depth" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    top, middle, bottom = nested_plan!(kb, "NE", bot)
    K.update_task!(kb, top; status = "ready", by = me)
    @test K.task(kb, middle).status == "ready" && K.task(kb, bottom).status == "ready"
    close(kb)
end

@zset "tasks move into and out of other tasks, never under one of their own" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    K.create_project!(kb, "Other"; key = "OT", by = me)
    elsewhere = K.create_task!(kb, "OT", "Elsewhere"; by = me)
    top, middle, bottom = nested_plan!(kb, "NE", bot)
    K.update_task!(kb, top; status = "ready", by = me)
    K.update_task!(kb, bottom; parent = "", by = me)
    @test K.task(kb, bottom).parent == "" && K.task(kb, middle).subtasks == 0
    K.update_task!(kb, bottom; parent = top, by = me)
    @test K.task(kb, bottom).parent == top && K.task(kb, top).subtasks == 2
    @test_throws ErrorException K.update_task!(kb, top; parent = middle, by = me)        # the middle is part of the top
    @test_throws ErrorException K.update_task!(kb, top; parent = elsewhere, by = me)     # another project
    close(kb)
end

@zset "a person's task is theirs; its subtasks assigned to an agent are the agent's to take" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    top, middle, bottom = nested_plan!(kb, "NE", bot)
    K.update_task!(kb, top; status = "ready", by = me)
    K.update_task!(kb, bottom; parent = top, by = me)
    K.update_task!(kb, top; status = "in_progress", assignee = "Rowan", by = me)
    K.update_task!(kb, middle; status = "ready", assignee = "Rowan", by = me)
    K.update_task!(kb, bottom; status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    @test K.next_task(kb, "NE") == bottom
    close(kb)
end

@zset "deleting a task takes its subtasks and the links to them; their numbers are not used again" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    top = K.create_task!(kb, "NE", "Top"; by = me)
    other = K.create_task!(kb, "NE", "Other"; by = me)
    gone = K.create_task!(kb, "NE", "Short-lived"; parent = top, subtasks = ["Under it"], by = me)
    K.link_task!(kb, other, "blocks", K.task(kb, gone).subtasks_list[1].ref; by = me)
    K.link_task!(kb, gone, "paper", "2402.00785"; by = me)
    @test K.delete_task!(kb, gone; by = me) == 2
    @test_throws K.Refusal K.task(kb, gone)
    @test !any(l -> l.kind == "blocks", K.task(kb, other).links)
    @test K.task(kb, top).activity[end].kind == "deleted" && K.task(kb, top).activity[end].text == gone
    @test K.create_task!(kb, "NE", "After"; by = me) != gone
    close(kb)
end

@zset "done tasks leave the board for the archive, with their subtasks, and can come back" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    open_one = K.create_task!(kb, "NE", "Still open"; status = "ready", by = me)
    arch = K.create_task!(kb, "NE", "Finished"; status = "done", subtasks = ["Its part"], by = me)
    @test_throws ErrorException K.archive_task!(kb, open_one; by = me)                          # not done
    @test K.archive_done!(kb, "NE"; by = me) == 1
    @test !any(t -> t.ref == arch, K.tasks(kb; project = "NE", limit = 1000)) && K.next_task(kb, "NE") !== arch
    @test [t.ref for t in K.tasks(kb; project = "NE", archived = true, top = true)] == [arch]
    @test !isempty(K.task(kb, arch).archived_at) && !isempty(K.task(kb, K.task(kb, arch).subtasks_list[1].ref).archived_at)
    K.archive_task!(kb, arch; undo = true, by = me)
    @test isempty(K.task(kb, arch).archived_at) && any(t -> t.ref == arch, K.tasks(kb; project = "NE", status = "done"))
    @test [e.kind for e in K.task(kb, arch).activity][end-1:end] == ["archived", "unarchived"]
    close(kb)
end

@zset "ASAP work is taken first, in the order it was marked so, until its priority changes" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    first_asap = K.create_task!(kb, "NE", "Urgent, asked first"; status = "ready", priority = 0, by = me)
    later_asap = K.create_task!(kb, "NE", "Urgent, asked later"; status = "ready", by = me)
    sleep(1.1)
    K.update_task!(kb, later_asap; priority = 0, by = me)
    @test K.next_task(kb, "NE") == first_asap && !isempty(K.task(kb, later_asap).asap_at)
    K.update_task!(kb, first_asap; priority = 1, by = me)
    @test K.next_task(kb, "NE") == later_asap && isempty(K.task(kb, first_asap).asap_at)
    # Priorities are named or numbered.
    @test (K.parse_priority("ASAP"), K.parse_priority("high"), K.parse_priority("3"), K.parse_priority(" ")) == (0, 1, 3, nothing)
    @test_throws "asap, high, normal or low" K.parse_priority("urgent")
    close(kb)
end

@zset "a declined plan leaves the board with its subtasks, kept with the reason, and can come back" begin
    # Only a person declines, and only a proposal.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    done = K.create_task!(kb, "NE", "Done already"; status = "done", by = me)
    plan = K.create_task!(kb, "NE", "Not now"; subtasks = ["Its step"], by = bot)
    @test_throws "Only a person" K.decline_task!(kb, plan; by = bot)
    @test_throws "Only a proposed plan" K.decline_task!(kb, done; by = me)
    K.decline_task!(kb, plan; reason = "Out of scope", by = me)
    @test !any(t -> t.ref == plan, K.tasks(kb; project = "NE", limit = 1000)) && !any(t -> t.ref == plan, K.waiting(kb).proposed)
    @test [t.ref for t in K.tasks(kb; project = "NE", declined = true, top = true)] == [plan]
    @test !any(t -> t.ref == plan, K.tasks(kb; project = "NE", archived = true))
    @test !isempty(K.task(kb, K.task(kb, plan).subtasks_list[1].ref).declined_at)
    @test occursin("declined it: Out of scope", K.format_task(K.task(kb, plan)))
    K.decline_task!(kb, plan; undo = true, by = me)
    @test K.task(kb, plan).status == "proposed" && any(t -> t.ref == plan, K.tasks(kb; project = "NE"))
    close(kb)
end

@zset "a task is done only with everything under it, and only what is done goes under a done task" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    given = K.create_task!(kb, "NE", "With a step"; subtasks = ["Its step"], by = me)
    sub = K.task(kb, given).subtasks_list[1].ref
    deeper = K.create_task!(kb, "NE", "Under the subtask"; parent = sub, by = me)
    @test (K.task(kb, given).subtasks, K.task(kb, given).subtasks_done) == (2, 0)          # every level below it
    # Refused while a subtask is open, unless they go too.
    @test_throws "has subtasks not done ($sub, $deeper)" K.update_task!(kb, given; status = "done", by = me)
    @test K.task(kb, given).status != "done"
    K.update_task!(kb, given; status = "done", with_subtasks = true, by = me)
    @test K.task(kb, sub).status == "done" && K.task(kb, deeper).status == "done" && K.task(kb, given).subtasks_done == 2
    @test K.task(kb, deeper).activity[end].kind == "status"
    # Moving or adding anything not done under it is refused, while a task done in the same move may go.
    loose = K.create_task!(kb, "NE", "Not done yet"; by = me)
    @test_throws "only what is done goes under a done task" K.update_task!(kb, loose; parent = given, by = me)
    K.update_task!(kb, loose; status = "done", parent = given, by = me)
    @test K.task(kb, loose).parent == given
    close(kb)
end

@zset "work added under a finished task sends it back, and a task leaving Done reopens those above it" begin
    # Agents take work sent back before anything new.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    closed = K.create_task!(kb, "NE", "Closed one"; status = "done", subtasks = ["Its piece"], by = me)
    piece = K.task(kb, closed).subtasks_list[1].ref
    late = K.create_task!(kb, "NE", "Late addition"; parent = closed, status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    @test K.task(kb, closed).status == "in_progress" && K.task(kb, closed).sent_back && !K.task(kb, late).sent_back
    K.update_task!(kb, late; status = "done", by = me)
    K.update_task!(kb, closed; status = "done", by = me)
    K.update_task!(kb, piece; status = "in_progress", by = me)
    @test K.task(kb, closed).status == "in_progress"
    close(kb)
end

@zset "work sent back from review goes back to its agent, with the request and what to add" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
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
    close(kb)
end

@zset "pages follow changes to the tasks" begin
    # A wait answers at once when it is behind, wakes on the next change, and gives up after its timeout.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    t = K.create_task!(kb, "NE", "Watched"; by = me)
    v = K.TASKS_VERSION[]
    @test K.wait_tasks_changed(v - 1) == v
    waiter = @async K.wait_tasks_changed(v; timeout = 10)
    sleep(0.3); K.note_task!(kb, t, "A change to wake the page"; by = me)
    @test timedwait(() -> istaskdone(waiter), 5) == :ok && fetch(waiter) > v
    t0 = time(); @test K.wait_tasks_changed(K.TASKS_VERSION[]; timeout = 0.5) == K.TASKS_VERSION[] && time() - t0 >= 0.4
    close(kb)
end

@zset "work is given to a person by name, or an agent by its id or name" begin
    # One that does not exist is refused, not added to the list. Without accounts, a person is whoever is named.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    t = K.create_task!(kb, "NE", "Someone's"; by = me)
    @test any(p -> p.id == K.AGENT_ASSIGNEE && p.agent && p.label == "Claude (agent)", K.people(kb))
    @test K.assignee_id(kb, "Claude (agent)") == K.assignee_id(kb, "Claude") == "agent:Claude" && K.assignee_id(kb, "rowan") == R
    @test_throws "No one called agent:Claudea" K.update_task!(kb, t; assignee = "agent:Claudea", by = me)
    @test_throws "No one called Bea" K.assignee_id(kb, "Bea")
    @test [p.id for p in K.people(kb) if p.agent] == K.AGENTS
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
