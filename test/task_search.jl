# Finding tasks: by their words and meaning, those a person took part in, and those a text is about.
# Each testset is a statement of the file (see runtests.jl).

@zset "searching the tasks: words in titles, plans and what is said on them, with filters" begin
    # The last word as a prefix; references first; the index following edits, notes and deletions.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    K.create_project!(kb, "Other"; key = "OT", by = me)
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
    @test isempty(K.search_tasks(kb, "lamp project:OT")) && isempty(K.search_tasks(kb, "\"unbalanced"))
    K.update_task!(kb, sx; title = "Calibrate the spectrometer", by = me)
    @test isempty(K.search_tasks(kb, "bolometer")) && sx in ref_of(K.search_tasks(kb, "spectrometer"))
    K.delete_task!(kb, sx; by = me)
    @test isempty(K.search_tasks(kb, "spectrometer")) && isempty(K.search_tasks(kb, "drifts"))
    close(kb)
end

@zset "searching the tasks by meaning as well as by their words" begin
    # A task found only for what it is about shows the text that was nearest, and one found both ways
    # ranks above one found by its words alone.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    mx = K.create_task!(kb, "NE", "Install the cryostat"; by = me)
    K.note_task!(kb, mx, "Cooling takes two days"; by = bot)
    ev = K.task(kb, mx).activity[end].id
    nearest(kb, text) = [(K.task_ref(kb, mx), "e:$ev")]
    hits = K.search_tasks(kb, "refrigeration schedule"; meaning = nearest)
    @test [h.ref for h in hits] == [mx] && hits[1].matches[1].field == "note" && hits[1].matches[1].snippet == "Cooling takes two days"
    other = K.create_task!(kb, "NE", "Order the cryostat cables"; by = me)
    @test [h.ref for h in K.search_tasks(kb, "cryostat"; meaning = nearest)][1:2] == [mx, other]
    @test Set(h.ref for h in K.search_tasks(kb, "cryostat"; meaning = nomeaning)) == Set([mx, other])
    docs = K.task_documents(kb)
    @test docs["t:$(K.task_ref(kb, mx))"][2] == "Install the cryostat" && docs["e:$ev"] == (K.task_ref(kb, mx), "Cooling takes two days")
    @test K.point_id("t:5") == K.TASK_POINT + 5 && K.point_id("e:7") == 7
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
