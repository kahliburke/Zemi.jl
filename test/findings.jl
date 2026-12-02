# Findings: claims with their evidence, made by people and agents, through the API and the tools.
# Each testset is a statement of the file (see runtests.jl).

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

@zset "findings through the Projects page's API: made, given evidence, changed, versioned and archived" begin
    kb, R, me, bot = for_rowan()
    api(args...) = api_call(kb, args...)
    api("POST", "/api/projects", Dict("name" => "Web", "key" => "web"))
    api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Draw the board"))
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
    close(kb)
end

@zset "findings through the agents' tools: drafted from a task, with sources; a person accepts them" begin
    kb, R, me, bot = for_rowan()
    root, id, plan = demo_project!(kb, me, bot)
    urgent = K.create_task!(kb, "DM", "Urgent"; status = "ready", by = me)
    wave = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 9], "wave.png"; by = "Claude for Ada", project = "DM")
    pdf = K.add_media!(kb, test_pdf("Tide gauge readings."), "scan.pdf"; by = "Ada", project = "DM")
    with_tools(kb) do tools, as_ada, as_bea
        @test as_ada(() -> tools["finding_draft"]("DM", "The key papers agree on the method"; task = urgent,
                                                    body = "Both @arXiv:2402.00785 and @$plan say so.")) == "Drafted DM-F1."
        @test startswith(as_bea(() -> tools["finding_draft"]("DM", "Not mine")), "⛔ No project DM")
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", "result:0.42"; detail = "[1]")), "⛔ detail is a JSON object")
        added = as_ada(() -> tools["finding_evidence"]("DM-F1", "result:0.42"; detail = "{\"notebook\": \"scan.jl\"}"))
        @test startswith(added, "Added source ")
        out = tools["finding"]("dm-f1")
        @test startswith(out, "DM-F1 [draft] The key papers agree on the method") && occursin("By Claude for Ada (agent)", out)
        @test occursin("- [", out) && occursin("] task $urgent (Urgent)", out) && occursin("result 0.42; notebook scan.jl", out)
        @test occursin("task $plan (", out) && occursin(", cited", out)
        noted = as_ada(() -> tools["finding_evidence"]("DM-F1", "@$urgent"; note = "Its scan **agrees**."))
        @test startswith(noted, "Added source ") && occursin("\n  Its scan **agrees**.\n", tools["finding"]("DM-F1"))
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", "@$urgent and @$plan")), "⛔ Name one source")
        @test as_ada(() -> tools["finding_update"]("DM-F1"; claim = "The key papers agree")) == "Updated DM-F1."
        @test occursin("DM-F1 [draft] The key papers agree", tools["findings"]("DM"))
        # Served, the answers give the addresses of the pages they name, to hand people.
        K.SERVED_AT[] = "https://kb.example.org"
        try
            at = "https://kb.example.org"
            @test endswith(tools["findings"]("DM"), "The key papers agree\n  $at/findings#DM-F1")
            out = tools["finding"]("DM-F1")
            @test occursin("\nPage: $at/findings#DM-F1\n", out) && occursin("\n  $at/projects#$urgent\n", out)
            @test as_ada(() -> tools["finding_update"]("DM-F1"; claim = "The key papers agree")) == "Updated DM-F1.\n  $at/findings#DM-F1"
            @test occursin("Page: $at/projects#$urgent", tools["task"](urgent))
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
        tools["finding_comment"]("DM-F1", "The wave: ![wave]($(wave.address)), and [the scan]($(pdf.address))")
        out = tools["finding"]("DM-F1")
        @test out != mcp_text(out) && occursin("\"mimeType\":\"image/png\"", out) && occursin("`$(pdf.address)`: a PDF", mcp_text(out))
    end
    close(kb)
end

@zset "what a project has found and works from comes with its next task" begin
    # Accepted and contested findings; its library counted by kind, with only what people said matters listed.
    kb, R, me, bot = for_rowan()
    demo_project!(kb, me, bot)
    with_tools(kb) do tools, as_ada, as_bea
        K.create_finding!(kb, "DM", "The key papers agree"; by = bot)
        K.update_finding!(kb, "DM-F1"; status = "contested", reason = "Only two papers.", by = me)
        K.create_finding!(kb, "DM", "The survey covers the field"; by = bot)
        K.update_finding!(kb, "DM-F2"; status = "accepted", by = me)
        @test startswith(tools["next_task"]("DM"), "## What DM has found (read one with `finding`)\n\n- DM-F2 The survey covers the field\n" *
                                                    "- DM-F1 [contested: Only two papers.] The key papers agree\n\n---\n\n")
        @test tools["findings"]("DM"; status = "superseded") == "No findings in DM superseded."
        for (key, title) in (("R1", "A data portal"), ("R2", "A news story"), ("R3", "A statistics yearbook"))
            K.put_resource!(kb, "zotero", K.Resource(; key, title, type = "dataset", projects = ["DM"]); read = false)
        end
        portal = K.resource_id("zotero", "R1")
        K.library_add!(kb, "DM", portal; why = "Where the rain records come from", by = me)
        ctx = tools["next_task"]("DM")
        @test occursin("## What DM works from\n\nIts library holds 3 resources", ctx) && occursin("`library(\"DM\")` lists them", ctx)
        @test occursin("- $portal A data portal: Where the rain records come from\n", ctx) && !occursin("A news story", ctx)
        @test occursin("- resource $portal (A data portal): Where the rain records come from", K.format_library(kb, "DM"))
    end
    close(kb)
end
