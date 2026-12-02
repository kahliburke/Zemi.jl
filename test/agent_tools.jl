# The agents' task tools: whom an agent acts for, plans and notes through them, what to work on next,
# waiting for people, and what agents are at work on. Each testset is a statement of the file (see
# runtests.jl).

@zset "an agent acts for whom its session names, with that person's access and no more" begin
    # Whom an agent works for comes from its MCP session (see `mcp_person`), not from the call. A shared
    # service serving /mcp refuses a call from no one it knows, rather than act as whoever runs it, and an
    # agent it opened for someone acts with that person's access. One giving its tools to this machine's
    # sessions instead (`--kaimon`) acts for whoever runs it.
    kb, R, me, bot = for_rowan()
    root, id, plan = demo_project!(kb, me, bot)
    with_tools(kb) do tools, as_ada, as_bea
        @test !any(f -> any(m -> :by in Base.kwarg_decl(m), methods(f)), values(tools))
        # An agent working for someone outside a project does not reach it.
        @test startswith(as_bea(() -> tools["plan"]("DM", "Not mine")), "⛔ No project DM")
        @test startswith(as_bea(() -> tools["task"](plan)), "⛔ No project DM") && !occursin("DM:", as_bea(() -> tools["projects"]()))
        K.SHARED_MODE[] = true
        try
            @test occursin("$plan [", tools["task"](plan))
            K.EMBEDDED[] = K.EmbeddedKaimon(; port = 1, key = "k", config_dir = mktempdir(), cache_dir = mktempdir())
            @test startswith(tools["task"](plan), "⛔ Not permitted: this tool call is from no one the service knows")
            @test startswith(tools["task_attach"](plan; path = "~/.ssh/id_ed25519"), "⛔ Not permitted")
            K.act_for!("zemi-chat-c1", K.session_owner("s-bea"))
            task_local_storage(:gate_agent_id, "zemi-chat-c1") do
                @test startswith(tools["task"](plan), "⛔ No project DM")
            end
            K.stop_acting!("zemi-chat-c1")
            task_local_storage(:gate_agent_id, "zemi-chat-c1") do
                @test startswith(tools["task"](plan), "⛔ Not permitted")
            end
        finally
            K.SHARED_MODE[] = false
            K.EMBEDDED[] = nothing
        end
    end
    close(kb)
end

@zset "an agent plans, notes and keeps milestones through its tools, for whom it works" begin
    # Plans are proposed, refusals come as answers, and changes are recorded for the agent's person.
    kb, R, me, bot = for_rowan()
    root, id, plan = demo_project!(kb, me, bot)
    with_tools(kb) do tools, as_ada, as_bea
        out = as_ada(() -> tools["plan"]("DM", "Survey the field"; body = "Find the key papers.", subtasks = "- Search\n- Read the top five\n\n"))
        @test occursin(r"DM-\d+ proposed, with 2 subtask\(s\)", out) && occursin("## Subtasks", out) && occursin("Claude for Ada (agent)", out)
        survey = ref_in(out)
        search = K.task(kb, survey).subtasks_list[1].ref
        @test startswith(tools["task_update"](survey; status = "ready"), "⛔ $survey waits for a person's approval")
        @test occursin("$plan [In progress", tools["tasks"](; project = "DM")) && !occursin(search, tools["tasks"](; project = "DM"))
        @test occursin(search, tools["tasks"](; project = "DM", all = true))
        noted = as_ada(() -> tools["task_note"](lowercase(survey), "Looked at the arXiv lists"))
        @test occursin("Noted on $survey (note ", noted)
        n = parse(Int, match(r"note (\d+)", noted)[1])
        @test as_ada(() -> tools["task_note_edit"](survey, n, "Looked at the arXiv listings")) == "Edited note $n on $survey."
        stamp = only(K.note_history(kb, n)).at
        @test occursin("[note $n, edited $stamp]: reported: Looked at the arXiv listings", tools["task"](survey))
        @test occursin("DM: Demo · ", tools["projects"](; path = root)) && occursin("No project for", tools["projects"](; path = tempdir()))
        @test startswith(tools["task"]("DM-404"), "⛔ No task DM-404")
        @test occursin("First · due 2026-11-01 · 0/1 done", tools["milestones"]("DM"))
        @test occursin("made active", tools["milestone_create"]("DM", "Second"; active = true))
        @test occursin("Second · 0/0 done · active", tools["milestones"]("DM")) && occursin("active milestone Second", tools["projects"]())
        @test occursin("First is DM's active milestone", tools["milestone_activate"]("DM", "First"))
        @test tools["milestone_update"]("DM", "Second"; due = "2026-11-20") == "Milestone Second of DM: due 2026-11-20."
        @test tools["milestone_update"]("DM", "Second"; due = "none") == "Milestone Second of DM: no end date."
        @test occursin("First is done", tools["milestone_done"]("DM", "First")) && occursin("open again", tools["milestone_done"]("DM", "First"; reopen = true))
    end
    close(kb)
end

@zset "a task sent back from review says so first, with what the person wrote, and is reworked first" begin
    kb, R, me, bot = for_rowan()
    root, id, plan = demo_project!(kb, me, bot)
    with_tools(kb) do tools, as_ada, as_bea
        K.update_task!(kb, plan; status = "review", by = bot)
        K.note_task!(kb, plan, "The second step misses the point."; by = me)
        K.update_task!(kb, plan; status = "ready", by = me)
        @test startswith(tools["task"](plan), "Sent back from review by Rowan, who wrote:\n> The second step misses the point.")
        K.update_task!(kb, plan; status = "in_progress", by = bot)
        @test startswith(tools["task"](plan), "Sent back")                  # while it is being reworked
        @test K.next_task(kb, "DM") == plan                                    # rework first
        K.update_task!(kb, plan; status = "review", by = bot)
        @test !startswith(tools["task"](plan), "Sent back")
    end
    close(kb)
end

@zset "what to work on next: approved, unblocked, highest priority first; with nothing, an agent waits for people" begin
    # Taking a task starts it. A project's description, set by its people, comes with work to do. A wait
    # hears what a person does, not what agents do, and ends at once on work approved before it began.
    kb, R, me, bot = for_rowan()
    root, id, plan, one, two = demo_project!(kb, me, bot)
    K.create_project!(kb, "Plain"; key = "PL", by = me)
    with_tools(kb) do tools, as_ada, as_bea
        K.update_task!(kb, plan; status = "review", by = bot)
        K.update_task!(kb, one; status = "done", by = me); K.update_task!(kb, two; status = "done", by = me)
        @test occursin("Nothing approved", tools["next_task"]("DM")) && occursin("task_wait", tools["next_task"]("DM"))
        K.update_project!(kb, "DM"; description = "Demo work: keep plans short.", by = me)
        @test startswith(tools["next_task"]("DM"), "Nothing approved")
        @test_throws "Only a person" K.update_project!(kb, "DM"; description = "Mine now", by = bot)
        waiter = @async tools["task_wait"]("DM"; minutes = 0.5)
        sleep(0.3)
        K.note_task!(kb, plan, "Agent chatter"; by = bot)
        sleep(0.3)
        @test !istaskdone(waiter)
        @test [w.agent for w in K.agents_at_work(kb, "DM").waiting] == [K.tool_actor().name]   # shown on the board while it waits
        K.note_task!(kb, plan, "Go ahead with it"; by = me)
        @test timedwait(() -> istaskdone(waiter), 10) == :ok
        heard = fetch(waiter)
        @test occursin(plan, heard) && occursin("Rowan wrote: Go ahead with it", heard) && !occursin("chatter", heard)
        @test startswith(tools["task_wait"]("DM"; minutes = 0.01), "Nothing from people on DM")
        low = K.create_task!(kb, "DM", "Low"; status = "ready", priority = 3, by = me)
        @test startswith(tools["next_task"]("DM"), "## Project DM: context from its people\n\nDemo work: keep plans short.")
        K.update_project!(kb, "DM"; description = "", by = me)
        @test !startswith(tools["next_task"]("DM"), "## Project")
        @test startswith(tools["task_wait"]("DM"; minutes = 5.0), "In DM, waiting for you already: $low is approved and unblocked")
        blocker = K.create_task!(kb, "DM", "Still open"; by = me)
        waiting = K.create_task!(kb, "DM", "Waiting"; status = "ready", priority = 1, by = me)
        urgent = K.create_task!(kb, "DM", "Urgent"; status = "ready", priority = 1, by = me)
        K.link_task!(kb, blocker, "blocks", waiting; by = me)
        @test K.next_task(kb, "DM") == urgent
        out = as_ada(() -> tools["next_task"]("DM"; take = true))
        @test K.task(kb, urgent).status == "in_progress" && K.task(kb, urgent).assignee == K.AGENT_ASSIGNEE
        # A task in a project with a codebase comes with how its commits name it; one in a project without, not.
        @test startswith(out, "Commits in DM's codebase that do this task end with a trailer line, `Tasks: $urgent`") &&
              occursin("\n\nTaken: $urgent", out) && only(K.commit_relations("Do it\n\nTasks: $urgent")) == (urgent => "part")
        @test K.commit_naming("PL-1") == "" && K.commit_naming(lowercase(urgent)) == K.commit_naming(urgent) != ""
        K.update_task!(kb, blocker; status = "done", by = me)
        @test K.next_task(kb, "DM") == waiting
        @test isempty(K.agents_at_work(kb, "DM").waiting)
    end
    close(kb)
end

@zset "what agents are at work on: tasks in progress they changed or read lately, and those above them" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Demo"; key = "DM", by = me)
    with_tools(kb) do tools, as_ada, as_bea
        urgent = K.create_task!(kb, "DM", "Urgent"; status = "in_progress", by = me)
        step = K.create_task!(kb, "DM", "A step"; parent = urgent, status = "in_progress", by = me)
        as_ada(() -> tools["task"](step))
        @test [(a.ref, a.agent, a.via) for a in K.agents_at_work(kb, "DM").tasks] == [(step, "Claude for Ada", ""), (urgent, "Claude for Ada", step)]
        K.update_task!(kb, step; status = "done", by = me)
        @test [a.ref for a in K.agents_at_work(kb, "DM").tasks] == [urgent]                  # read through its step lately
    end
    close(kb)
end
