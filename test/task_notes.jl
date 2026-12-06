# Notes on tasks: questions between people and agents, @-references, editing and removing notes,
# and notifications of what waits on people. Each testset is a statement of the file (see runtests.jl).

# Rowan's plan in NE, taken on by them and under way, with its step in review and the task under that
# step given to the agents: (plan, step).
function rowans_plan!(kb, me, bot)
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    top, middle, bottom = nested_plan!(kb, "NE", bot)
    K.update_task!(kb, top; status = "ready", by = me)
    K.update_task!(kb, top; status = "in_progress", assignee = "Rowan", by = me)
    K.update_task!(kb, middle; status = "review", assignee = "Rowan", by = me)
    K.update_task!(kb, bottom; status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    return top, middle
end

@zset "what waits on a person: plans to approve once, proposals under approved work, review, and their own" begin
    kb, R, me, bot = for_rowan()
    top, middle = rowans_plan!(kb, me, bot)
    under = K.create_task!(kb, "NE", "Proposed under an approved task"; parent = top, by = bot)
    plan = K.create_task!(kb, "NE", "A plan of its own"; subtasks = ["Its step"], by = bot)
    w = K.waiting(kb; me = R)
    @test under in [t.ref for t in w.proposed] && plan in [t.ref for t in w.proposed]
    @test !any(t -> t.parent == plan, w.proposed)                                   # a plan's steps come with it
    @test [t.ref for t in w.review] == [middle] && [t.ref for t in w.mine] == [top, middle]
    @test isempty(K.waiting(kb).mine)
    close(kb)
end

@zset "an agent's question waits on the task's assignee until they reply to it" begin
    # A comment that is not a reply, or an agent's progress, answers nothing.
    kb, R, me, bot = for_rowan()
    top, middle = rowans_plan!(kb, me, bot)
    q1 = K.note_task!(kb, top, "Should the bottom task stay under it?"; kind = "question", by = bot)
    asked_of(who) = [(t.ref, t.question, t.asker) for t in K.waiting(kb; me = who).questions]
    @test asked_of(R) == [(top, "Should the bottom task stay under it?", "Claude for Rowan")]
    @test isempty(asked_of("Bea")) && isempty(K.waiting(kb).questions)
    progress = K.note_task!(kb, top, "Still checking"; kind = "progress", by = bot)
    K.note_task!(kb, top, "Looking at it."; by = me)
    @test length(asked_of(R)) == 1
    @test_throws "a reply is to a question" K.note_task!(kb, top, "Seen"; by = me, reply_to = progress)
    @test_throws "A reply is a comment" K.note_task!(kb, top, "Done"; kind = "progress", by = bot, reply_to = q1)
    @test_throws "Only a question" K.note_task!(kb, top, "Hello"; by = me, to = "agents")
    K.note_task!(kb, top, "Yes, keep it there."; by = me, reply_to = q1)
    @test isempty(asked_of(R))
    # An agent waiting for people (task_wait) is told what answers its question.
    @test occursin("Rowan answered note $q1: Yes, keep it there.", K.people_events_text(K.people_events(kb, "NE", q1)))
    @test occursin("asked Rowan (answered): Should", K.format_task(K.task(kb, top)))
    @test_throws ErrorException K.note_task!(kb, top, "?"; kind = "shout", by = bot)
    close(kb)
end

@zset "a question asked back goes to whoever asked the first, which waits on its answer meanwhile" begin
    kb, R, me, bot = for_rowan()
    top, middle = rowans_plan!(kb, me, bot)
    asked_of(who) = [(t.ref, t.question, t.asker) for t in K.waiting(kb; me = who).questions]
    q2 = K.note_task!(kb, top, "Shall I split it?"; kind = "question", by = bot)
    back = K.note_task!(kb, top, "Split how?"; kind = "question", by = me, reply_to = q2)
    @test isempty(asked_of(R))
    a = K.asked_of_agents(kb, "NE")
    @test [(t.ref, t.question, t.note) for t in a] == [(top, "Split how?", back)]
    @test occursin("Rowan asked [note $back]: Split how?", K.questions_text(a))
    states() = Dict(e.id => e.state for e in K.task(kb, top).activity if e.kind == "question")
    @test states()[q2] == "asked back" && states()[back] == "open"
    K.note_task!(kb, top, "In two, by phase."; by = bot, reply_to = back)
    @test isempty(K.asked_of_agents(kb, "NE")) && asked_of(R) == [(top, "Shall I split it?", "Claude for Rowan")]
    @test states()[q2] == "open" && states()[back] == "answered"
    K.note_task!(kb, top, "Yes, split it."; by = me, reply_to = q2)
    @test isempty(asked_of(R)) && states()[q2] == "answered"
    close(kb)
end

@zset "a person's question goes to the agents until one replies, and the answer waits on the asker" begin
    # Shown before the next task; the answer waits until they write on the task again or mark it resolved.
    kb, R, me, bot = for_rowan()
    top, middle = rowans_plan!(kb, me, bot)
    K.create_project!(kb, "Other"; key = "OT", by = me)
    w1 = K.note_task!(kb, middle, "Why is this in Review?"; kind = "question", by = me)
    a = K.asked_of_agents(kb, "NE")
    @test [(t.ref, t.question, t.asker) for t in a] == [(middle, "Why is this in Review?", "Rowan")]
    @test isempty(K.waiting(kb; me = R).questions) && isempty(K.asked_of_agents(kb, "OT"))
    @test occursin("asked the agents (waiting for an agent's reply): Why", K.format_task(K.task(kb, middle)))
    @test_throws "Ask someone else" K.note_task!(kb, middle, "Me?"; kind = "question", by = me, to = "Rowan")
    K.note_task!(kb, middle, "Its subtasks are done."; by = bot)                                  # not a reply
    @test length(K.asked_of_agents(kb, "NE")) == 1
    K.note_task!(kb, middle, "Its subtasks are done."; by = bot, reply_to = w1)
    @test isempty(K.asked_of_agents(kb, "NE"))
    answered() = [(t.ref, t.question, t.answer, t.answerer) for t in K.waiting(kb; me = R).answered]
    @test answered() == [(middle, "Why is this in Review?", "Its subtasks are done.", "Claude for Rowan")]
    @test isempty(K.waiting(kb; me = "Ada").answered) && isempty(K.waiting(kb).answered)
    w2 = K.note_task!(kb, middle, "Which ones?"; kind = "question", by = me)
    @test isempty(answered()) && any(t -> t.ref == middle, K.asked_of_agents(kb, "NE"))
    K.note_task!(kb, middle, "All three."; by = bot, reply_to = w2)
    @test answered() == [(middle, "Which ones?", "All three.", "Claude for Rowan")]
    K.resolve_question!(kb, middle, w2; by = me)
    @test isempty(answered())
    @test_throws "No open question" K.resolve_question!(kb, middle, w2; by = me)
    @test occursin("asked the agents (resolved): Which ones?", K.format_task(K.task(kb, middle)))
    close(kb)
end

@zset "a question on a task no one is assigned goes to anyone, until resolved or the task is done" begin
    # An agent resolves only its own.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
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
    close(kb)
end

@zset "@-references are read from prose, not code, each once, and shown to agents plainly" begin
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
end

@zset "each @-reference in a note or plan becomes a link of its task, once" begin
    # Not a task that does not exist, nor the task itself.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    one = K.create_task!(kb, "NE", "One"; by = me)
    two = K.create_task!(kb, "NE", "Two"; by = me)
    K.note_task!(kb, two, "Builds on @$one, see @arXiv:2402.00785; not @NE-999 or @$two."; by = me)
    linked() = [(l.kind, l.target) for l in K.task(kb, two).links]
    @test ("task", one) in linked() && ("paper", "2402.00785") in linked() && !any(l -> l[2] in ("NE-999", two), linked())
    n = length(linked())
    K.note_task!(kb, two, "Again @$one"; by = bot)
    @test length(linked()) == n
    made = K.create_task!(kb, "NE", "Follows @$one"; body = "Ask @[Rowan](person:Rowan).", by = me)
    @test Set((l.kind, l.target, l.label) for l in K.task(kb, made).links) == Set([("task", one, ""), ("person", "Rowan", "")])
    @test !any(e -> e.kind == "link", K.task(kb, made).activity)                 # the text shows them
    K.update_task!(kb, made; body = "Read @[Dana Iles](author:iles|d).", by = me)
    @test ("author", "iles|d", "Dana Iles") in [(l.kind, l.target, l.label) for l in K.task(kb, made).links]
    @test occursin("Read @Dana Iles (author iles|d).", K.format_task(K.task(kb, made)))
    # What the picker offers for what is typed.
    @test ("task", one) in [(m.kind, m.target) for m in K.at_reference_matches(kb, lowercase(one))]
    @test all(m -> m.kind in K.AT_REFERENCE_KINDS, K.at_reference_matches(kb, ""))
    close(kb)
end

@zset "a note is edited by its author, or by a person for their agent's; the earlier text is kept" begin
    # Links and search follow the edit; another's agent's notes only as a maintainer.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    other = K.create_task!(kb, "NE", "Elsewhere"; by = me)
    t = K.create_task!(kb, "NE", "Runs"; by = me)
    K.update_task!(kb, t; status = "ready", by = me)
    linked() = [(l.kind, l.target) for l in K.task(kb, t).links]
    note = K.note_task!(kb, t, "Checked the stochastic runs"; kind = "progress", by = bot)
    K.execute!(kb, "UPDATE task_events SET at = ? WHERE id = ?", ("2026-01-07T23:55:04Z", note))
    @test K.edit_note!(kb, t, note, "Checked the deterministic runs against @arXiv:2501.00001"; by = bot) == note
    edited = only(e for e in K.task(kb, t).activity if e.id == note)
    @test edited.text == "Checked the deterministic runs against @arXiv:2501.00001" && !isempty(edited.edited_at) && edited.kind == "progress"
    @test [h.text for h in K.note_history(kb, note)] == ["Checked the stochastic runs"] && only(K.note_history(kb, note)).who == bot.name
    @test ("paper", "2501.00001") in linked()
    @test any(h -> h.ref == t, K.search_tasks(kb, "deterministic"; meaning = nomeaning)) &&
          !any(h -> h.ref == t, K.search_tasks(kb, "stochastic"; meaning = nomeaning))
    K.edit_note!(kb, t, note, "Checked the deterministic runs"; by = me, maintainer = true)   # a maintainer corrects any agent's
    @test length(K.note_history(kb, note)) == 2
    rowans = K.note_task!(kb, t, "Ran the deterministic case"; kind = "progress", by = K.agent("Claude for Rowan"; id = R))
    @test K.edit_note!(kb, t, rowans, "Ran the deterministic case twice"; by = me) == rowans
    @test_throws "agents working for them" K.edit_note!(kb, t, rowans, "Changed"; by = K.person("Bea"))
    beas = K.note_task!(kb, t, "Bea's agent's progress"; kind = "progress", by = K.agent("Claude for Bea"; id = "bea@x.org"))
    @test_throws "agents working for them" K.edit_note!(kb, t, beas, "Changed"; by = me)
    @test K.edit_note!(kb, t, rowans, "Ran the deterministic case, twice"; by = K.person("Bea"), maintainer = true) == rowans
    latest_edit = last(K.note_history(kb, note)).at
    @test occursin("$(edited.at) $(edited.who) (agent) [note $note, edited $latest_edit]: reported: Checked the deterministic runs", K.format_task(K.task(kb, t)))
    mine = K.note_task!(kb, t, "My own words"; by = me)
    @test_throws "An agent edits only its own" K.edit_note!(kb, t, mine, "Changed"; by = bot)
    @test_throws "their own notes" K.edit_note!(kb, t, mine, "Changed"; by = K.person("Bea"))
    @test_throws "A note needs text" K.edit_note!(kb, t, mine, "  "; by = me)
    @test_throws "No note" K.edit_note!(kb, other, mine, "Elsewhere"; by = me)
    status = first(e.id for e in K.task(kb, t).activity if e.kind == "status")
    @test_throws "Only comments" K.edit_note!(kb, t, status, "Moved"; by = me)
    # An edited question stays the question it was.
    asked = K.note_task!(kb, t, "Which runs?"; kind = "question", by = bot)
    K.edit_note!(kb, t, asked, "Which runs, deterministic or stochastic?"; by = bot)
    @test only(e for e in K.task(kb, t).activity if e.id == asked).kind == "question"
    close(kb)
end

@zset "a note is removed by whoever may edit it, from the activity and search; its replies stay" begin
    # The activity keeps that it was removed.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    t = K.create_task!(kb, "NE", "Runs"; by = me)
    K.update_task!(kb, t; status = "ready", by = me)
    status = first(e.id for e in K.task(kb, t).activity if e.kind == "status")
    asked = K.note_task!(kb, t, "Which seed did the stochastic runs use?"; kind = "question", by = me)
    reply = K.note_task!(kb, t, "Seed 7."; kind = "comment", reply_to = asked, by = bot)
    @test_throws "An agent removes only its own" K.remove_note!(kb, t, asked; by = bot)
    @test_throws "their own notes" K.remove_note!(kb, t, asked; by = K.person("Bea"))
    @test_throws "Only comments" K.remove_note!(kb, t, status; by = me)
    K.remove_note!(kb, t, asked; by = me)
    act = K.task(kb, t).activity
    @test !any(e -> e.id == asked, act) && any(e -> e.id == reply, act) && last(act).kind == "removed" && last(act).detail["kind"] == "question"
    @test occursin("removed a question (note $asked)", K.format_task(K.task(kb, t)))
    @test !any(h -> h.ref == t, K.search_tasks(kb, "seed did"; meaning = nomeaning))
    @test_throws "No note" K.remove_note!(kb, t, asked; by = me)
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

@zset "portable task note numbers and edit histories" begin
    kb = open_kb(temp_config())
    writer = K.person("Fern")
    for key in ("LAKE", "MOSS")
        K.create_project!(kb, key; key, by = writer)
        K.create_task!(kb, key, "Observe the sample"; by = writer)
    end
    lake, moss = "LAKE-1", "MOSS-1"
    # Two distinct question rows carry the same public source number.
    function question(ref, text)
        tid = K.task_ref(kb, ref)
        row = K.insert_row!(kb, """INSERT INTO task_events (task_id, number, at, who, by_person, kind, text, to_whom)
            VALUES (?, 25, ?, ?, ?, 'question', ?, 'agents')""", (tid, "2024-01-05T12:00:00Z", writer.name, writer.id, text))
        K.index_note!(kb, tid, row, text)
        return row
    end
    lrow = question(lake, "Keep the lake sample?")
    mrow = question(moss, "Keep the moss sample?")
    @test lrow != mrow && lrow != 25 && mrow != 25
    @test_throws Exception question(lake, "A duplicate")
    @test Set((q.ref, q.note) for q in K.waiting_questions(kb)) == Set([(lake, 25), (moss, 25)])
    @test K.edit_note!(kb, moss, 25, "Keep the violet sample?"; by = writer) == 25
    @test only(K.note_history(kb, moss, 25)).text == "Keep the moss sample?"
    @test isempty(K.note_history(kb, lake, 25))
    api(path) = K.handle(kb, K.HTTP.Request("GET", path))
    @test only(K.JSON.parse(String(api("/api/tasks/MOSS-1/notes/25/history").body)))["text"] == "Keep the moss sample?"
    @test isempty(K.JSON.parse(String(api("/api/tasks/LAKE-1/notes/25/history").body)))
    @test api("/api/tasks/MOSS-1/notes/$mrow/history").status == 404
    @test K.meaning_match(kb, "e:$mrow").event == 25
    hits = K.search_tasks(kb, "violet"; meaning = (db, terms) -> Tuple{Int,String}[])
    @test only(hits).ref == moss && only(only(hits).matches).event == 25
    me = K.local_caller(kb)
    addr = K.person_id(me)
    K.execute!(kb, "UPDATE task_events SET to_whom = 'person', to_person = ? WHERE id = ?", (addr, lrow))
    K.execute!(kb, "UPDATE task_events SET to_whom = 'anyone' WHERE id = ?", (mrow,))
    notices() = filter(n -> n.section == "questions", K.waiting_items(kb, me))
    @test only(notices()).ref == lake
    K.execute!(kb, "UPDATE task_events SET to_whom = 'person', to_person = ? WHERE id = ?", (addr, mrow))
    items = notices()
    @test length(Set(n.key for n in items)) == 2
    for n in items
        payload = K.notification(kb.config, K.JSON.parse(K.JSON.json([n])))
        @test endswith(payload["url"], "#$(n.ref)/25")
    end
    reply = K.note_task!(kb, moss, "Yes"; by = K.person("Elm"), reply_to = 25)
    answered = only(K.answered_questions(kb, writer.id))
    @test (answered.ref, answered.note, answered.answer_note) == (moss, 25, reply)
    @test reply > 25
    activity = K.task(kb, moss).activity
    @test only(e for e in activity if e.id == reply).reply_to == 25
    @test only(e for e in activity if e.id == 25).state == "answered"
    @test only(K.waiting_questions(kb)).ref == lake
    K.resolve_question!(kb, lake, 25; by = writer)
    K.remove_note!(kb, moss, 25; by = writer)
    @test api("/api/tasks/MOSS-1/notes/25/history").status == 404
    @test only(e for e in K.task(kb, lake).activity if e.id == 25).text == "Keep the lake sample?"
    close(kb)
end

@zset "migrating a task note keeps its old link" begin
    c = temp_config()
    legacy = K.KB(c, K.SQLite.DB(K.db_path(c)), ReentrantLock())
    # Construct the schema immediately before public note numbers were introduced.
    version = findfirst(m -> any(s -> startswith(s, "ALTER TABLE task_events ADD COLUMN number "), m), K.MIGRATIONS) - 1
    K.transaction(legacy) do
        for migration in K.MIGRATIONS[1:version], sql in migration
            K.execute!(legacy, sql)
        end
        K.execute!(legacy, "INSERT OR REPLACE INTO kv VALUES ('schema_version', ?)", (string(version),))
        K.execute!(legacy, "INSERT INTO projects (id, key, name, created_at) VALUES (1, 'LAKE', 'Lake', '2024-01-01')")
        K.execute!(legacy, """INSERT INTO tasks (id, project_id, number, title, status, position, created_by, created_at, updated_at)
            VALUES (1, 1, 2, 'Samples', 'ready', 1, 'Fern', '2024-01-01', '2024-01-01')""")
        K.execute!(legacy, """INSERT INTO task_events (id, task_id, at, edited_at, who, kind, text)
            VALUES (25, 1, '2024-01-01', '2024-01-02', 'Fern', 'comment', 'Second draft')""")
        K.execute!(legacy, """INSERT INTO task_note_edits (event_id, at, who, text)
            VALUES (25, '2024-01-02', 'Fern', 'First draft')""")
    end
    close(legacy)
    kb = open_kb(c)
    note = only(K.task(kb, "LAKE-2").activity)
    history = K.note_history(kb, "LAKE-2", 25)
    @test note.id == 25 && only(history).text == "First draft"

    # Stage that public record in a second database, where local event 25 already belongs to MOSS.
    target = open_kb(temp_config())
    writer = K.person("Fern")
    for key in ("LAKE", "MOSS")
        K.create_project!(target, key; key, by = writer)
    end
    K.create_task!(target, "MOSS", "Control sample"; by = writer)
    K.create_task!(target, "LAKE", "First sample"; by = writer)
    ref = K.create_task!(target, "LAKE", "Second sample"; by = writer)
    @test ref == "LAKE-2"
    K.execute!(target, """INSERT INTO task_events (id, task_id, at, who, kind, text)
        VALUES (25, ?, '2024-01-01', 'Elm', 'comment', 'Control')""", (K.task_ref(target, "MOSS-1"),))
    row = K.insert_row!(target, """INSERT INTO task_events (task_id, number, at, edited_at, who, kind, text)
        VALUES (?, ?, ?, ?, ?, ?, ?)""", (K.task_ref(target, ref), note.id, note.at, note.edited_at, note.who, note.kind, note.text))
    for h in history
        K.execute!(target, "INSERT INTO task_note_edits (event_id, at, who, by_agent, text) VALUES (?, ?, ?, ?, ?)",
                   (row, h.at, h.who, h.by_agent, h.text))
    end
    copied = only(e for e in K.task(target, ref).activity if e.id == 25)
    @test copied.local_id != note.local_id
    @test Base.structdiff(copied, (; local_id = 0)) == Base.structdiff(note, (; local_id = 0))
    @test K.note_history(target, ref, 25) == history
    @test only(e for e in K.task(target, "MOSS-1").activity if e.id == 25).text == "Control"
    close(target)
    @test K.note_task!(kb, "LAKE-2", "Third draft"; by = K.person("Fern")) == 26
    close(kb)
end
