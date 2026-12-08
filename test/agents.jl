# Agents and models: summaries, the summarizers, studies, the tools and MCP.
# Each testset is a statement of the file (see runtests.jl).

@zset "agent steps" begin
    ev(title, input) = Dict("kind" => "tool_use", "data" => Dict("call" => Dict("title" => title, "rawInput" => input)))
    step(title, input) = K.agent_step(ev(title, input)).says
    @test step("mcp__kaimon__slate_add_cell", Dict("id" => "setup", "kind" => "code")) == "adding a code cell `setup`"
    @test step("mcp__kaimon__slatembse_run", Dict("cell" => "fig")) == "running cell `fig`"
    @test step("mcp__kaimon__slate_run", Dict("cell" => "")) == "running the notebook"
    @test step("mcp__kaimon__slate_edit_cell", Dict("cell" => "b20")) == "changing cell `b20`"
    @test step("Read", Dict("file_path" => "/x/paper.pdf", "pages" => "1-20")) == "reading the paper (pages 1-20)"
    @test step("mcp__kaimon__slate_pkg", Dict("notebook" => "n")) == "checking the notebook's packages"
    @test step("mcp__kaimon__slate_pkg", Dict("packages" => ["CairoMakie"])) == "adding packages: CairoMakie"
    @test K.agent_step(Dict("kind" => "assistant_text", "data" => Dict())) === nothing
    # The notebook a Slate tool answered with an address for, from the agent's log of events.
    home = mktempdir()
    mkpath(joinpath(home, "kaimon", "agents"))
    write(joinpath(home, "kaimon", "agents", "a1.events.jsonl"),
          K.JSON.json(Dict("kind" => "tool_result", "data" => Dict("text" => "Serving /x/computed-1.jl at http://127.0.0.1:8765/n/computed_1"))) * "\n" *
          K.JSON.json(Dict("kind" => "assistant_text", "data" => Dict("text" => "see http://127.0.0.1:9/n/not_a_tool"))) * "\n")
    @test withenv(() -> K.agent_urls("a1"), "XDG_CACHE_HOME" => home) == ["http://127.0.0.1:8765/n/computed_1"]
    # The service's own Kaimon logs them in its cache, which it is told of.
    @test withenv(() -> K.agent_urls("a1"), "KAIMON_CACHE_DIR" => joinpath(home, "kaimon"), "XDG_CACHE_HOME" => mktempdir()) ==
          ["http://127.0.0.1:8765/n/computed_1"]
    # A call is named as it starts, before its inputs are written, and looking up a tool is not a step.
    @test K.agent_step(Dict("kind" => "tool_use", "data" => Dict("call" => Dict("title" => "Write", "rawInput" => nothing)))).says == "writing"
    @test K.agent_step(Dict("kind" => "tool_use", "data" => Dict("call" => Dict("title" => "ToolSearch")))) === nothing
    @test step("Write", Dict("file_path" => "/c/files/recruits.svg")) == "drawing a figure"
    @test step("Write", Dict("file_path" => "/c/files/explorer.html")) == "building a page"
end

@zset "studies" begin
    HTTP, JSON = K.HTTP, K.JSON
    dir = mktempdir()
    write(joinpath(dir, "study.toml"), """
        title = "Restoration"
        question = "What has been done?"
        audience = "A newcomer."
        context = "Notebooks and a cluster."
        [[themes]]
        name = "Restoration methods"
        description = "Coral gardening and larval reseeding."
        queries = ["coral gardening"]
        arxiv = ["abs:restoration"]
        [[themes]]
        name = "AI, computation & GPUs"
        queries = ["surrogate"]
        arxiv = ["abs:GPU"]
        [[syntheses]]
        name = "Overview"
        slug = "overview"
        instructions = "Answer the question."
        """)
    study = load_study(dir)
    @test study.audience == "A newcomer." && [K.slugify(t.name) for t in study.themes] == ["restoration-methods", "ai-computation-gpus"]
    @test only(study.syntheses).slug == "overview"

    # Overlaps and crossings between themes.
    paper(id, year; page = "papers/$(K.page_slug(id)).md") =
        K.EvidencePaper(; id, title = "Paper $id", authors = ["A. Author"], year, strength = 1.0, queries = 1, passages = K.Passage[], page)
    ev = [study.themes[1] => [paper("2401.00001", "2024"), paper("2401.00002", "2023")],
          study.themes[2] => [paper("2401.00002", "2023"), paper("2401.00003", "2023")]]
    @test theme_overlaps(ev) == [2 1; 1 2]
    @test [(c.paper.id, c.themes) for c in crossings(ev, "Restoration methods")] == [("2401.00002", ["AI, computation & GPUs"])]
    @test theme_timeline(ev)[2] == ("AI, computation & GPUs" => [("2023", 2)])

    # Candidates: what the searches find that the knowledge base lacks, with the themes that found it.
    meta(id) = K.PaperMeta(; doc_id = id, version = "v1", title = "On $id", abstract = "", authors = String[],
                           published = "2024-01-01", updated = "2024-01-01", primary_category = "physics.ao-ph", categories = String[])
    kb = open_kb(temp_config(; layers = Layer[], ollama_url = "http://127.0.0.1:1"))
    add_papers!(kb, ["2401.00001"])
    fake(q, c; max_results) = q == "abs:restoration" ? [meta("2401.00001"), meta("2401.00009")] : [meta("2401.00009"), meta("2401.00008")]
    cands = find_candidates(kb, study; search = fake)
    @test [c.meta.doc_id for c in cands] == ["2401.00009", "2401.00008"] && all(c -> isnan(c.similarity), cands)
    @test only(c.themes for c in cands if c.meta.doc_id == "2401.00009") == ["Restoration methods", "AI, computation & GPUs"]

    # Drafts: written by the summarizer, kept while their inputs stand, never over an edit.
    asked = Ref(0)
    port = 19000 + rand(0:999)
    chat = HTTP.serve!("127.0.0.1", port) do req
        HTTP.URI(req.target).path == "/v1/models" && return HTTP.Response(200, "{}")
        asked[] += 1
        reply = "A section citing [arXiv:2401.00001] and [arXiv:2999.99999]."
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))])))
    end
    try
        s = Summarizer(; name = "writer", url = "http://127.0.0.1:$port/v1", model = "m")
        kb2 = open_kb(temp_config(; layers = Layer[], summarizers = [s], summarizer = "writer", code_summarizer = "writer", judge = "writer"))
        add_papers!(kb2, ["2401.00001"])
        K.execute!(kb2, "UPDATE papers SET title = 'Paper one', authors = '[\"Ada Lovelace\"]', published = '2024-01-02', abstract = 'About it.'")
        theme = study.themes[1]
        papers = [paper("2401.00001", "2024")]
        @test draft_theme!(kb2, study, theme, papers).written && asked[] == 1
        @test draft_theme!(kb2, study, theme, papers).reason == "up to date" && asked[] == 1
        @test draft_theme!(kb2, study, theme, papers; force = true).written && asked[] == 2
        path = joinpath(dir, "restoration-methods.md")
        write(path, read(path, String) * "\nMy own note.\n")
        @test draft_theme!(kb2, study, theme, papers; force = true).reason == "edited since it was drafted" && asked[] == 2
        @test draft_synthesis!(kb2, study, only(study.syntheses)).written && asked[] == 3
        shown = draft_markdown(kb2, study, "restoration-methods")
        @test occursin("[@arXiv:2401.00001]", shown) && occursin("(arXiv:2999.99999)", shown)
        bib = read(write_study_bib(kb2, study), String)
        @test occursin("@article{arXiv:2401.00001,", bib) && occursin("author = {Lovelace, Ada}", bib)
        @test occursin("journal = {arXiv preprint arXiv:2401.00001}", bib)
        @test occursin("docpage = {kb/papers/2401-00001.md}", bib) && occursin("url = {https://arxiv.org/abs/2401.00001}", bib)
        @test !occursin("2999.99999", bib)                                                   # not in the knowledge base
        md(x) = sprint(show, MIME("text/markdown"), x)
        text = study_text(kb2, study, "restoration-methods")
        @test md(text) == shown && sprint(show, MIME("text/plain"), text) == shown          # whole, either way
        @test occursin("Not drafted yet", md(study_text(kb2, study, "missing")))
        table = md(papers_table(kb2, papers))
        @test occursin("| [Paper 2401.00001](slate-docpage:kb/papers/2401-00001.md) · Author | abstract |", table)
        @test occursin("2401-00002.md", md(crossings_table(ev, "Restoration methods")))
        @test K.document_page_source(kb2, "2401.00001") == "papers/2401-00001.md"
        @test occursin("| Paper 2401.00001 · Author | abstract |", md(papers_table(kb2, [paper("2401.00001", "2024"; page = nothing)])))
        @test startswith(md(overlaps_table(ev)), "| | Restoration methods | AI, computation & GPUs |")
        @test occursin("My own note.", shown)
        close(kb2)
    finally
        close(chat)
    end
    close(kb)
end

@zset "summarizer configuration" begin
    path = tempname() * ".toml"
    write(path, """
        summarizer = "opus-agent-pdf"
        judge = "local-judge"

        [[summarizers]]
        name = "local-judge"
        kind = "agent"
        model = "ollama:qwen3:32b"
        reads = "text"
        """)
    c = K.validate(K.load_config(path))
    @test c.summarizer == "opus-agent-pdf" && c.code_summarizer == "deepseek-v4.1-flash"
    @test K.summarizer(c, "local-judge").kind == :agent && K.summarizer(c, "local-judge").reads == :text
    @test K.summarizer(c, "deepseek-flash").kind == :api                   # the defaults stay alongside
    summary_layers = [l for l in c.layers if !isempty(l.source) && !l.trial]
    @test all(l -> l.source == "opus-agent-pdf", summary_layers)
    # A codebase's summaries come from the code summarizer.
    @test K.summarizer_for(c, first(summary_layers), "code-demo").name == "deepseek-v4.1-flash"
    @test K.summarizer_for(c, first(summary_layers), "2609.00001").name == "opus-agent-pdf"
    @test K.validate(Config(; code_summarizer = "opus-agent-code")) isa Config          # agents summarize code too
    @test_throws ErrorException K.validate(Config(; judge = "nobody"))
    # Layers of summaries are named for whose summaries they embed: the summarizer's model.
    l = first(summary_layers)
    @test occursin(r"^(paper|section) summaries by opus · ", K.ranking_label(c, l.name))
    @test K.ranking_label(c, "keyword") == "keyword"
end

@zset "agent summarizer" begin
    # A stand-in for Kaimon's agent tools that plays the agent: asked to follow BRIEF.md, it writes a
    # summary for every section task.md lists; asked anything else, it answers from its working directory.
    opened = Dict{String,String}()
    replies = Dict{String,String}()
    sent = String[]
    usage = Dict("inputTokens" => 37, "outputTokens" => 11, "cacheReadTokens" => 2100, "cacheCreationTokens" => 380)
    skip_file = Ref(false)         # the next code batch leaves out a file
    fake(name, args) = if name == :agent_open
        opened[args["id"]] = args["cwd"]
        # Summarizers only read and write files, in their own folder; the tutor also searches the
        # knowledge base. What they are linked to (a PDF, a codebase) they may read too. An ACP agent is
        # held to them by Kaimon's specialist preset, its file tools named as it names them.
        acp = K.acp_model(args["model"])
        files = acp ? K.ACP_FILE_TOOLS : K.file_tools(args["cwd"])
        @test args["allowed_tools"] == (startswith(args["id"], "zemi-chat-") ? [files; K.tutor_tools()] : files) &&
              args["permission"] == (acp ? "specialist" : "default") && get(args, "only", false) === !acp   # those tools and no others
        acp || @test all(t -> endswith(t, "(/" * realpath(args["cwd"]) * "/**)"), files)
        @test args["confine_allow"] == K.agent_reads(args["cwd"])
        isdir(joinpath(args["cwd"], "repo")) && @test realpath(joinpath(args["cwd"], "repo")) in args["confine_allow"]
        startswith(args["id"], "zemi-chat-") && @test args["effort"] == "medium"     # quick turns, to converse
        K.JSON.json(Dict("agent_id" => args["id"]))
    elseif name == :agent_send
        push!(sent, args["text"])
        dir = opened[args["agent_id"]]
        if occursin("BRIEF-files.md", args["text"])
            task = only(m[1] for m in eachmatch(r"(files-[\w-]+)\.md", args["text"]))
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "$task.md"), String))]
            @test isdir(joinpath(dir, "repo"))
            skip_file[] && !endswith(task, "-again") && (skip_file[] = false; pop!(ords))     # an agent passing over a file
            write(joinpath(dir, "$task.json"), K.JSON.json(Dict(o => "File $o." for o in ords)))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF-tree.md", args["text"])
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "tree.md"), String))]
            write(joinpath(dir, "tree.json"), K.JSON.json(Dict("dirs" => Dict(o => "Directory $o." for o in ords),
                                                                "codebase" => "A demo.\nTopics: demo")))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF-part.md", args["text"])
            task = only(m[1] for m in eachmatch(r"(part-\d+)\.md", args["text"]))
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "$task.md"), String))]
            @test all(o -> occursin("=== $o: ", read(joinpath(dir, "$task.txt"), String)), ords)
            write(joinpath(dir, "$task.json"), K.JSON.json(Dict(o => "Part section $o." for o in ords)))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF-whole.md", args["text"])
            @test occursin("Part section 1.", read(joinpath(dir, "whole.md"), String))
            write(joinpath(dir, "whole.json"), K.JSON.json(Dict("paper" => "The document.\nTopics: x")))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF.md", args["text"])
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "task.md"), String))]
            @test occursin("First words", read(joinpath(dir, "paper.txt"), String))
            write(joinpath(dir, "summaries.json"), K.JSON.json(Dict(
                "sections" => Dict(o => "Section $o, read whole." for o in ords), "paper" => "The paper.\nTopics: a, b")))
            replies[args["agent_id"]] = "Written."
        else
            replies[args["agent_id"]] = "Seen: " * join(sort(readdir(dir)), ", ")
        end
        K.JSON.json(Dict("turn" => 1))
    elseif name == :agent_status
        K.JSON.json(Dict("status" => haskey(opened, args["agent_id"]) ? "idle" : "dead"))
    elseif name == :agent_output
        K.JSON.json(Dict("done" => true, "status" => "idle", "text" => replies[args["agent_id"]],
                         "usage" => usage))
    else
        "{}"
    end
    saved = K.AGENT_CALL[]
    K.AGENT_CALL[] = fake
    try withenv("XDG_CACHE_HOME" => mktempdir()) do
        s = Summarizer(; name = "agent-t", kind = :agent, model = "opus", reads = :text)
        api = Summarizer(; name = "api-t", url = "http://127.0.0.1:1", model = "m")
        kb = open_kb(temp_config(layers = Layer[], summarizers = [s, api], summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t"))
        add_papers!(kb, ["2609.00001"])
        piece(kind, text, sec) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, sec, kind == :heading ? 1 : 0, "")
        sections = [K.Section(1, 1, "1", "1. One", "1. One", 1, 1), K.Section(2, 1, "2", "2. Two", "2. Two", 1, 1)]
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [piece(:heading, "1. One", 1), piece(:paragraph, repeat("First words. ", 30), 1),
                                                          piece(:heading, "2. Two", 2), piece(:paragraph, repeat("Second words. ", 30), 2)], sections))
        function total(summary, doc)
            rs = summaries(kb, doc; summarizer = summary.name)
            return map(k -> sum(skipmissing(getproperty(r, k) for r in rs)),
                       (:input_tokens, :output_tokens, :cache_read_tokens, :cache_creation_tokens))
        end
        @test summarize_paper!(kb, s, "2609.00001") == 3                  # two sections and the paper
        @test total(s, "2609.00001") == (37, 11, 2100, 380)
        @test [x.text for x in summaries(kb, "2609.00001"; summarizer = "agent-t")] ==
              ["The paper.\nTopics: a, b", "Section 1, read whole.", "Section 2, read whole."]
        source = K.paper_json(K.site_paper(kb, "2609.00001"; related = false))["provenance"]
        @test source.model == "opus" && source.summarizer == s.name && source.read_mode == "text"
        @test source.prompt_version == K.prompt_version(s) && !isempty(source.input_sha) && !isempty(source.created_at)
        n = length(opened)
        @test summarize_paper!(kb, s, "2609.00001") == 0 && length(opened) == n   # current: no agent opened
        # A paper summary from an older brief is out of date even when every section summary is current.
        K.execute!(kb, "UPDATE summaries SET input_sha = 'older' WHERE unit_key = 'p:2609.00001'")
        @test summarize_paper!(kb, s, "2609.00001") == 3 && length(opened) == n + 1
        # Whether reading the paper again would replace the agent's summaries, which sync limits.
        same = open_kb(Config(; data_dir = kb.config.data_dir, collection_prefix = "zemi_test", summarizers = [s, api],
                              summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t",
                              layers = [Layer(; name = "paper-summary-t", model = "m", unit = :paper, source = "agent-t")]))
        @test K.agent_summaries(kb, s, "2609.00001") == :current && !K.resummarizes(same, "2609.00001")
        @test K.resummarizes(same, "2609.00001"; newer = true)                  # a newer version is read whole again
        add_papers!(kb, ["2609.00002"])
        @test K.agent_summaries(kb, s, "2609.00002") == :none && !K.resummarizes(same, "2609.00002"; newer = true)
        K.execute!(kb, "UPDATE summaries SET input_sha = 'older' WHERE unit_key = 's:2609.00001:1'")
        @test K.agent_summaries(kb, s, "2609.00001") == :stale && K.resummarizes(same, "2609.00001")
        close(same)
        # A long document: only the out-of-date section is read again, in its batch, then the whole.
        n = length(opened)
        @test K.agent_summarize_long!(kb, s, "2609.00001", K.section_texts(kb, "2609.00001"); batch_chars = 10) == 2
        @test length(opened) == n + 2 && K.agent_summaries(kb, s, "2609.00001") == :current
        @test total(s, "2609.00001") == (74, 22, 4200, 760)
        @test [x.text for x in summaries(kb, "2609.00001"; summarizer = "agent-t")] ==
              ["The document.\nTopics: x", "Part section 1.", "Section 2, read whole."]
        # An agent that sees images but not a PDF is given the paper's figures, as cut from it, with their captions.
        codex = Summarizer(; name = "codex-t", kind = :agent, model = "acp:codex", reads = :figures)
        write(joinpath(mkpath(K.figures_dir(kb.config, "2609.00001")), "fig-1.webp"), "image")
        p1 = K.paper_id(kb, "2609.00001")
        K.execute!(kb, """INSERT INTO figures (paper_id, kind, number, label, caption, file) VALUES
                          (?, 'figure', 1, 'Figure 1', 'Figure 1: A flow.', 'fig-1.webp'), (?, 'table', 2, 'Table 2', 'Lost.', 'table-2.webp')""", (p1, p1))
        @test summarize_paper!(kb, codex, "2609.00001") == 3
        given = K.agents_dir("codex-t", "2609.00001")
        @test readdir(joinpath(given, "figures")) == ["fig-1.webp"] && !islink(joinpath(given, "figures", "fig-1.webp"))
        @test read(joinpath(given, "figures.md"), String) == "- figures/fig-1.webp: Figure 1: A flow.\n"
        @test occursin("images in figures/", read(joinpath(given, "BRIEF.md"), String))
        # Asked for the text alone, it reads the text alone.
        @test summarize_paper!(kb, Summarizer(; name = "codex-text", kind = :agent, model = "acp:codex", reads = :text), "2609.00001") == 3
        @test !ispath(joinpath(K.agents_dir("codex-text", "2609.00001"), "figures")) &&
              !occursin("figures/", read(joinpath(K.agents_dir("codex-text", "2609.00001"), "BRIEF.md"), String))

        # An agent that reads the PDF is judged by the PDF and the section list: reading the same PDF
        # better leaves its summaries current, where a text reader's go out of date.
        pdf = Summarizer(; name = "agent-pdf", kind = :agent, model = "opus", reads = :pdf)
        pid = K.paper_id(kb, "2609.00001")
        K.execute!(kb, "UPDATE parses SET file_sha = 'pdf-1' WHERE paper_id = ?", (pid,))
        K.import_summaries!(kb, pdf, "2609.00001"; sections = Dict(1 => "One.", 2 => "Two."), paper = "Paper.\nTopics: a")
        @test K.agent_summaries(kb, pdf, "2609.00001") == :current
        # External imports have no usage report. A PDF worker reports one total for the whole paper.
        counts = only(r for r in K.contents_json(kb, [])["summaries"] if r["summarizer"] == pdf.name)
        @test counts["input"] === counts["output"] === counts["cache_read"] === counts["cache_creation"] === nothing
        source = joinpath(mktempdir(), "source.pdf")
        write(source, "%PDF-1.4")
        K.execute!(kb, "INSERT INTO files VALUES (?, ?, 'pdf-1', 8, ?)", (pid, source, K.now_iso()))
        K.execute!(kb, "DELETE FROM summaries WHERE summarizer = ?", (pdf.name,))
        @test summarize_paper!(kb, pdf, "2609.00001") == 3
        @test total(pdf, "2609.00001") == (37, 11, 2100, 380)
        @test summarize_paper!(kb, pdf, "2609.00001") == 0 && total(pdf, "2609.00001") == (37, 11, 2100, 380)
        @test occursin("Summaries by agent-pdf (opus): 3 for 1 paper(s), 37 input / 11 output tokens, 2100 cache read / 380 cache write tokens (reported only)", K.format_status(kb))
        counts = only(r for r in K.contents_json(kb, [])["summaries"] if r["summarizer"] == pdf.name)
        @test (counts["cache_read"], counts["cache_creation"]) == (2100, 380)
        K.execute!(kb, "UPDATE blocks SET text = text || ' Read better.' WHERE paper_id = ? AND kind = 'paragraph'", (pid,))
        @test K.agent_summaries(kb, pdf, "2609.00001") == :current && K.agent_summaries(kb, s, "2609.00001") == :stale
        K.execute!(kb, "UPDATE parses SET file_sha = 'pdf-2' WHERE paper_id = ?", (pid,))
        @test K.agent_summaries(kb, pdf, "2609.00001") == :stale                   # another PDF
        # Summaries judged by the text, as before, are judged by the PDF once the knowledge base opens.
        texts = K.section_texts(kb, "2609.00001")
        old(text) = K.summary_input_sha(pdf, text)
        K.execute!(kb, "UPDATE summaries SET input_sha = ? WHERE paper_id = ? AND summarizer = 'agent-pdf' AND unit_key = 'p:2609.00001'",
                   (old(K.paper_input(texts)), pid))
        for t in texts
            K.execute!(kb, "UPDATE summaries SET input_sha = ? WHERE paper_id = ? AND summarizer = 'agent-pdf' AND unit_key = ?",
                       (old(t.text), pid, "s:2609.00001:$(t.ord)"))
        end
        K.execute!(kb, "DELETE FROM kv WHERE key = 'pdf_summary_keys'")
        again = open_kb(Config(; data_dir = kb.config.data_dir, collection_prefix = "zemi_test", summarizers = [s, api, pdf],
                               summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t", layers = Layer[]))
        @test K.agent_summaries(again, pdf, "2609.00001") == :current && K.rekey_pdf_summaries!(again) == 0   # once
        close(again)
        K.execute!(kb, "UPDATE blocks SET text = replace(text, ' Read better.', '') WHERE paper_id = ?", (pid,))

        # A conversation with the tutor about a paper: its folder holds the paper and what is known of
        # it, the reply is written as it comes, and the conversation is kept and goes on.
        chat = K.ask_chat!(kb, "2609.00001", "What does it do?")
        for _ in 1:200
            last(K.chat_messages(kb, chat).messages).status == "thinking" || break
            sleep(0.05)
        end
        c = K.chat_messages(kb, chat)
        @test c.doing === nothing                                       # answered: nothing in progress
        @test [m.role for m in c.messages] == ["user", "tutor"] && last(c.messages).status == "done"
        @test occursin("context.md", last(c.messages).text) && occursin("paper.txt", last(c.messages).text)
        @test occursin("## Its sections, summarized", read(joinpath(K.agents_dir("chats", chat), "context.md"), String))
        @test only(K.chats(kb, "2609.00001")).title == "What does it do?"
        # What the tutor writes into files/ is served, and nothing else in or beyond its folder.
        files = joinpath(K.agents_dir("chats", chat), "files")
        write(joinpath(files, "plot.svg"), "<svg/>"); write(joinpath(files, "page.html"), "<p>hi</p>")
        @test K.chat_file(kb, chat, "plot.svg") == joinpath(files, "plot.svg")
        @test all(n -> K.chat_file(kb, chat, n) === nothing, ["../context.md", "context.md", ".x", "", "missing.png"])
        @test K.chat_file(kb, "nochat", "plot.svg") === nothing
        page = K.chat_file_response(K.chat_file(kb, chat, "page.html"))
        @test K.HTTP.header(page, "Content-Security-Policy") == "sandbox allow-scripts"
        @test K.HTTP.header(K.chat_file_response(joinpath(files, "plot.svg")), "Content-Type") == "image/svg+xml"
        K.ask_chat!(kb, "2609.00001", "And then?"; chat)
        for _ in 1:200
            last(K.chat_messages(kb, chat).messages).status == "thinking" || break
            sleep(0.05)
        end
        @test length(K.chat_messages(kb, chat).messages) == 4 && length(K.chats(kb, "2609.00001")) == 1
        @test_throws ErrorException K.ask_chat!(kb, "2609.00001", "  ")
        # A tutoring profile reaches the agent as a guideline not to be repeated, and is never stored: the
        # conversation keeps its hash, and passes it on again only when it changes.
        note = K.profile_note("- Stage: PhD student")
        @test occursin("- Stage: PhD student", note) && occursin("only as a guideline", note) && occursin("Include nothing", note)
        @test K.profile_note("  ") == "" && occursin("Never include anything from it", K.tutor_system(Config()))
        wait_reply(c; on = kb) = for _ in 1:200
            last(K.chat_messages(on, c).messages).status == "thinking" || break
            sleep(0.05)
        end
        n = length(sent)
        pc = K.ask_chat!(kb, "2609.00001", "Where to start?"; profile = "- Stage: PhD student"); wait_reply(pc)
        @test occursin("- Stage: PhD student", sent[end]) && length(sent) == n + 1
        K.ask_chat!(kb, "2609.00001", "And next?"; chat = pc, profile = "- Stage: PhD student"); wait_reply(pc)
        @test !occursin("Stage:", sent[end])                                         # unchanged: not sent again
        K.ask_chat!(kb, "2609.00001", "Simpler?"; chat = pc, profile = "- Stage: Undergraduate"); wait_reply(pc)
        @test occursin("- Stage: Undergraduate", sent[end])                          # changed: sent again
        stored = K.query(kb, "SELECT * FROM chats WHERE id = ?", (pc,))
        @test !any(v -> v isa AbstractString && occursin("Stage:", v), values(first(stored)))
        @test !any(m -> occursin("Stage:", m.text), K.chat_messages(kb, pc).messages)
        # The tutor on another agent Kaimon runs, which reads the paper's text rather than its PDF.
        codex = Summarizer(; name = "codex-agent", kind = :agent, model = "acp:codex", reads = :text)
        other = open_kb(Config(; data_dir = kb.config.data_dir, collection_prefix = "zemi_test", summarizers = [s, api, pdf, codex],
                               summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t", tutor = "codex-agent", layers = Layer[]))
        oc = K.ask_chat!(other, "2609.00001", "What is new?"); wait_reply(oc; on = other)
        @test last(K.chat_messages(other, oc).messages).status == "done"
        @test occursin("The paper's text is in paper.txt", sent[end]) && !occursin("paper.pdf", sent[end])
        close(other)
        # One question: the preamble and attachments are files in the agent's directory, removed after.
        pdf = tempname() * ".pdf"
        write(pdf, "%PDF-1.4")
        answer = K.ask(s, "system", "What do you see?"; preamble = "The paper.", pdfs = [pdf])
        @test answer == "Seen: $(basename(pdf)), preamble.txt"
        @test !any(startswith("ask-"), readdir(K.agents_dir("agent-t")))

        # A codebase: files in batches, then its directories and the whole; only what changed is redone.
        repo = mktempdir()
        mkpath(joinpath(repo, "src"))
        write(joinpath(repo, "README.md"), "# Demo\n\n" * repeat("A demo package that adds numbers. ", 12))
        write(joinpath(repo, "src", "Demo.jl"), "module Demo\n" * join("add$i(a, b) = a + b + $i\n" for i in 1:20) * "end\n")
        write(joinpath(repo, "src", "More.jl"), join("more$i() = $i\n" for i in 1:40))
        code = add_codebase!(kb, repo; name = "Demo")
        K.parse_code!(kb, code)
        before = length(opened)
        @test K.agent_summarize_code!(kb, s, code; batch_chars = 400) == 3 + 1 + 1   # 3 files, src/, the codebase
        calls = length(opened) - before
        @test total(s, code) == (37 * calls, 11 * calls, 2100 * calls, 380 * calls)
        @test K.agent_summarize_code!(kb, s, code) == 0
        write(joinpath(repo, "src", "More.jl"), join("more$i() = $i + 1\n" for i in 1:40))
        K.parse_code!(kb, code)
        @test K.agent_summarize_code!(kb, s, code) == 1 + 1 + 1                       # More.jl, src/, the codebase
        # A file the agent passes over is asked for once more.
        write(joinpath(repo, "src", "More.jl"), join("more$i() = $i + 2\n" for i in 1:40))
        K.parse_code!(kb, code)
        skip_file[] = true
        @test K.agent_summarize_code!(kb, s, code) == 1 + 1 + 1 && !skip_file[]
        retried = only(r for r in summaries(kb, code; summarizer = s.name) if isequal(r.input_tokens, 74))
        @test (retried.cache_read_tokens, retried.cache_creation_tokens) == (4200, 760)
        @test any(startswith(f, "files-1-again") for f in readdir(K.agents_dir("agent-t", code)))
        @test only(x.text for x in summaries(kb, code; summarizer = "agent-t") if startswith(x.unit, "p:")) == "A demo.\nTopics: demo"
        # Agents that return only the older counters still have measurable input and output.
        delete!(usage, "cacheReadTokens")
        delete!(usage, "cacheCreationTokens")
        @test isequal(K.summary_turn(s, mktempdir(), "Read the folder."; system = "Test"), (37, 11, missing, missing))
        close(kb)
    end
    finally
        K.AGENT_CALL[] = saved
    end
end

@zset "agents opened on any agent Kaimon runs" begin
    # Kaimon holds an agent to its tools one way for the Claude CLI and another for an ACP agent
    # (`only` is refused for one), and the two name their file tools differently.
    asked = Ref{Dict{String,Any}}()
    saved = K.AGENT_CALL[]
    K.AGENT_CALL[] = (name, args) -> (asked[] = args; K.JSON.json(Dict("agent_id" => args["id"])))
    dir = mktempdir()
    try
        opened(model; kw...) = (K.open_agent(dir; id = "a", model, kw...); asked[])
        claude = opened("opus"; tools = ["mcp__kaimon__zemi_search"])
        @test claude["permission"] == "default" && claude["only"] === true
        @test claude["allowed_tools"] == [K.file_tools(dir); "mcp__kaimon__zemi_search"]
        for model in ("acp:codex", "acp:opencode:opencode/minimax-m3", "acp:gemini")
            a = opened(model; tools = ["mcp__kaimon__zemi_search"], effort = "medium")
            @test a["model"] == model && a["permission"] == "specialist" && !haskey(a, "only")
            @test a["allowed_tools"] == ["read", "write", "edit", "mcp__kaimon__zemi_search"]
            @test a["confine_allow"] == K.agent_reads(dir)
        end
        @test opened("ollama:qwen3:14b")["only"] === true            # a local model: as the CLI
        @test K.acp_model("acp:codex") && !K.acp_model("opus") && !K.acp_model("ollama:qwen3:14b")
        # What each agent reads of a paper: as much as its config asks, as far as the agent can. Claude
        # reads the PDF; Codex the text and the figures; an OpenCode model what its config says, found
        # when it was chosen; other agents and local models the text.
        reads(model, r = :pdf) = K.reading(K.Summarizer(; name = "s", kind = :agent, model, reads = r))
        @test reads("opus") == reads("acp:claude") == reads("acp:claude:sonnet") == :pdf
        @test reads("acp:codex") == :figures && reads("acp:gemini") == reads("ollama:qwen3:14b") == :text
        @test reads("acp:opencode:opencode/minimax-m3") == :pdf && reads("acp:opencode:opencode/minimax-m3", :figures) == :figures
        @test reads("opus", :text) == reads("acp:codex", :text) == :text && reads("opus", :figures) == :figures
        @test K.reads_pdf(K.Summarizer(; name = "s", kind = :agent, model = "opus")) &&
              !K.reads_pdf(K.Summarizer(; name = "s", kind = :agent, model = "acp:codex"))
        # OpenCode is asked what its models take in, once for each provider.
        saved_models = K.OPENCODE_MODELS[]
        lists = Ref(0)
        K.OPENCODE_MODELS[] = provider -> (lists[] += 1; provider == "zen" ? """
            zen/sees
            {
              "id": "sees",
              "capabilities": {"input": {"text": true, "image": true, "pdf": false}}
            }
            zen/reads
            {
              "id": "reads",
              "capabilities": {"input": {"text": true, "image": true, "pdf": true}}
            }
            zen/words
            {
              "id": "words",
              "capabilities": {"input": {"text": true, "image": false}}
            }
            """ : error("no provider $provider"))
        try
            empty!(K.OPENCODE_INPUTS)
            @test K.agent_reading("acp:opencode:zen/reads") == :pdf && K.agent_reading("acp:opencode:zen/sees") == :figures
            @test K.agent_reading("acp:opencode:zen/words") == K.agent_reading("acp:opencode:zen/other") == :text && lists[] == 1
            @test K.agent_reading("acp:opencode:gone/x") == K.agent_reading("acp:opencode") == :text && lists[] == 2
        finally
            K.OPENCODE_MODELS[] = saved_models
            empty!(K.OPENCODE_INPUTS)
        end
        # A shared service runs only agents whose tools Kaimon binds: not Codex or Gemini, which run their own.
        @test K.agent_tools_bound("opus") && K.agent_tools_bound("ollama:qwen3:14b") && K.agent_tools_bound("acp:claude") &&
              K.agent_tools_bound("acp:opencode:opencode/minimax-m3")
        @test !K.agent_tools_bound("acp:codex") && !K.agent_tools_bound("acp:gemini:gemini-3-pro")
        @test K.acp_parts("acp:opencode:opencode/glm-5") == ("opencode", "opencode/glm-5") && K.acp_parts("acp:codex") == ("codex", "")
        shared = K.ServiceConfig(; mode = :shared)
        @test_throws "Kaimon does not hold to its folder" K.validate(Config(; service = shared, tutor = "codex-agent"))
        @test K.validate(Config(; service = shared, tutor = "opencode-agent")) isa Config
        @test K.validate(Config(; tutor = "codex-agent")) isa Config                      # one person's own agent
        offered(c) = [m["id"] for m in K.model_choices_json(c)]
        @test "opencode-agent" in offered(Config(; service = shared)) && !any(in(offered(Config(; service = shared))), ("codex", "gemini"))
        @test all(in(offered(Config())), ("codex", "gemini", "opencode-agent"))
    finally
        K.AGENT_CALL[] = saved
    end
end

@zset "hosted models" begin
    HTTP, JSON = K.HTTP, K.JSON
    keyfile = tempname()
    write(keyfile, "# The key:\n\nsk-test\n")
    @test K.resolve_key("file:$keyfile", "t") == "sk-test" && K.resolve_key("", "t") == ""
    placeholder = tempname()
    write(placeholder, "# Paste the key on the next line.\n\n")
    @test_throws ErrorException K.resolve_key("file:$placeholder", "t")
    withenv("ZEMI_TEST_KEY" => "from-env") do
        @test K.resolve_key("env:ZEMI_TEST_KEY", "t") == "from-env"
    end
    @test_throws ErrorException K.resolve_key("file:/nonexistent/key", "t")
    @test_throws ErrorException K.resolve_key("plain-key", "t")
    # A model's refusal, thrown in one of the tasks that summarize, is told as itself: no task, no stack trace.
    e = try asyncmap(_ -> K.upstream_failed("Summarizer s answered HTTP 401: expired"), 1:2; ntasks = 2); nothing catch e; e end
    @test !(e isa K.Refusal) && K.failure_message(e) == "Summarizer s answered HTTP 401: expired"
    @test K.error_status(e) == 502 && K.reason(e) == "Summarizer s answered HTTP 401: expired"
    @test K.failure_message(ErrorException("plain")) == "plain"
    # OpenCode's key: one typed on the setup page, else its login, else OPENCODE_API_KEY (a container's).
    data = mktempdir()
    withenv("XDG_DATA_HOME" => data, "OPENCODE_API_KEY" => nothing, "ZEMI_CONFIG" => joinpath(data, "config", "config.toml")) do
        @test_throws "no OPENCODE_API_KEY set" K.resolve_key("opencode", "t")
        withenv(() -> (@test K.resolve_key("opencode", "t") == "from-env"), "OPENCODE_API_KEY" => "from-env")
        mkpath(joinpath(data, "opencode"))
        write(joinpath(data, "opencode", "auth.json"), K.JSON.json(Dict("opencode" => Dict("key" => "from-login"))))
        withenv(() -> (@test K.resolve_key("opencode", "t") == "from-login"), "OPENCODE_API_KEY" => "from-env")
        K.write_private(joinpath(data, "config", "opencode_key"), "typed\n")
        @test K.resolve_key("opencode", "t") == "typed"
    end

    seen = Dict{String,Any}()
    port = 18000 + rand(0:999)
    # A stand-in for an OpenAI-compatible API: embeddings come back out of order, as the API allows.
    server = HTTP.serve!("127.0.0.1", port) do req
        body = JSON.parse(String(req.body))
        seen[req.target] = (; auth = HTTP.header(req, "Authorization"), body)
        endswith(req.target, "/embeddings") || return HTTP.Response(200, JSON.json(Dict(
            "choices" => [Dict("message" => Dict("content" => "ok"))], "usage" => Dict())))
        data = [Dict("index" => i - 1, "embedding" => [Float64(length(t)), 1.0]) for (i, t) in enumerate(body["input"])]
        HTTP.Response(200, JSON.json(Dict("data" => reverse(data))))
    end
    try
        l = Layer(; name = "hosted", model = "m", unit = :chunk, url = "http://127.0.0.1:$port/v1", key = "file:$keyfile")
        @test K.embed(Config(), l, ["a", "bbb", "cc"]) == [Float32[1, 1], Float32[3, 1], Float32[2, 1]]
        @test seen["/v1/embeddings"].auth == "Bearer sk-test" && seen["/v1/embeddings"].body["model"] == "m"
        # Each summarizer sends its own request fields: a temperature by default, or what it names.
        K.complete(Summarizer(; name = "a", url = "http://127.0.0.1:$port/a", model = "m"), "s", "p")
        K.complete(Summarizer(; name = "b", url = "http://127.0.0.1:$port/b", model = "m",
                              request = Dict{String,Any}("reasoning_effort" => "low")), "s", "p")
        @test seen["/a/chat/completions"].body["temperature"] == 0.2
        b = seen["/b/chat/completions"].body
        @test b["reasoning_effort"] == "low" && !haskey(b, "temperature")
        # A PDF goes ahead of the prompt as a file part.
        pdf = tempname() * ".pdf"
        write(pdf, "%PDF-1.4 test")
        K.complete(Summarizer(; name = "c", url = "http://127.0.0.1:$port/c", model = "m"), "s", "the prompt"; pdfs = [pdf])
        parts = seen["/c/chat/completions"].body["messages"][2]["content"]
        @test parts[1]["type"] == "file" && parts[1]["file"]["filename"] == basename(pdf)
        @test parts[1]["file"]["file_data"] == "data:application/pdf;base64," * K.base64encode("%PDF-1.4 test")
        @test parts[2] == Dict("type" => "text", "text" => "the prompt")
    finally
        close(server)
    end
end

@zset "JSON in LLM replies" begin
    @test K.reply_json("{\"a\": \"mischaracterizes \\(p\\).\"}", "t")["a"] == "mischaracterizes \\(p\\)."     # LaTeX in a string
    @test K.reply_json("{\"a\": \"C:\\\\(x) and \\\\\\\\\"}", "t")["a"] == "C:\\(x) and \\\\"                   # real escaped backslashes
    @test K.reply_json("{\"a\": \"\\upsilon, \\u00e9, a\\nb\"}", "t")["a"] == "\\upsilon, é, a\nb"
    # Quotation marks a model left unescaped inside a string are read as text.
    @test K.reply_json("{\"why\": \"whether the \"last intact chain\" holds\", \"n\": 2}", "t") ==
          Dict("why" => "whether the \"last intact chain\" holds", "n" => 2)
    @test_throws "does not parse" K.reply_json("{\"a\": [1 2]}", "t")
    @test K.reply_json("Here: {\"a\": [1]} as asked", "t")["a"] == [1]
    @test_throws ErrorException K.reply_json("no object here", "t")
end

@zset "judging summaries" begin
    HTTP, JSON = K.HTTP, K.JSON
    port = 18000 + rand(0:999)
    # A judge that rates by content, so scores reach the right summarizer however the letters are shuffled.
    calls = Ref(0)
    server = HTTP.serve!("127.0.0.1", port) do req
        calls[] += 1
        content = JSON.parse(String(req.body))["messages"][2]["content"]
        prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
        verdict = Dict(m[1] => Dict("accuracy" => occursin("careful", m[2]) ? 5 : 2, "coverage" => 4, "specificity" => 3,
                                    "errors" => occursin("careful", m[2]) ? String[] : ["made up"])
                       for m in eachmatch(r"\[([A-Z])\]\n(.*?)(?=\n\n\[|\n\nThe summarizers)"s, prompt))
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => JSON.json(verdict)))], "usage" => Dict())))
    end
    try
        kb = open_kb(temp_config(layers = Layer[]))
        add_papers!(kb, ["2609.00001"])
        piece(kind, text, sec) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, sec, kind == :heading ? 1 : 0, "")
        sections = [K.Section(1, 1, "1", "1. One", "1. One", 1, 1), K.Section(2, 1, "2", "2. Two", "2. Two", 1, 1)]
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [piece(:heading, "1. One", 1), piece(:paragraph, repeat("First words. ", 30), 1),
                                                          piece(:heading, "2. Two", 2), piece(:paragraph, repeat("Second words. ", 30), 2)], sections))
        pid = K.paper_id(kb, "2609.00001")
        for ord in 1:2, (name, text) in ("careful" => "A careful summary.", "sloppy" => "A sloppy summary.")
            K.execute!(kb, "INSERT INTO summaries VALUES (?, ?, ?, 'm', 1, 'x', ?, 1, 1, ?, NULL, NULL, NULL)", (pid, "s:2609.00001:$ord", name, text, K.now_iso()))
        end
        judge = Summarizer(; name = "judge", url = "http://127.0.0.1:$port", model = "m")
        r = judge_summaries(kb, judge, ["sloppy", "careful"]; ids = ["2609.00001"], sections = 5)
        @test [s.summarizer for s in r.summary] == ["careful", "sloppy"]
        careful = first(r.summary)
        @test careful.sections == 2 && careful.accuracy == 5.0 && careful.sections_with_errors == 0.0
        @test last(r.summary).accuracy == 2.0 && last(r.summary).errors_per_section == 1.0
        @test length(r.details) == 4 && isempty(r.failed)
        n = calls[]
        @test judge_summaries(kb, judge, ["sloppy", "careful"]; ids = ["2609.00001"], sections = 5).summary == r.summary
        @test calls[] == n                                         # verdicts are stored, not paid for twice
        @test occursin("First words.", K.judge_preamble(K.read_paper(kb, "2609.00001")))
        close(kb)
    finally
        close(server)
    end
end

@zset "summaries" begin
    HTTP, JSON = K.HTTP, K.JSON
    calls = Ref(0)
    port = 18000 + rand(0:999)
    # A stand-in for an OpenAI-compatible chat completions endpoint.
    server = HTTP.serve!("127.0.0.1", port) do req
        calls[] += 1
        content = JSON.parse(String(req.body))["messages"][2]["content"]
        prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
        # Replies depend on their input, as a real model's do.
        reply = occursin("\"document_type\"", prompt) ?
                    """Here it is: {"document_type": "journal article", "venue": "Design Journal", "year": 1999,
                    "authors": ["Ada Lovelace"], "category": "cs.MA", "secondary_categories": ["cs.AI"],
                    "research_areas": ["engineering design"], "methods": ["agent-based search"], "applications": ["gear trains"],
                    "keywords": ["agents", "Pareto"], "one_line": "Agents design machines.", "relevance": 2,
                    "relevance_note": "Design optimization, as in MBSE."}""" :
                occursin("Section summaries:", prompt) ? "Paper summary.\nTopics: a, b" :
                "Summary of a section ($(length(prompt)) characters)."
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))],
            "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 5))))
    end
    try
        s = Summarizer(; name = "fake", url = "http://127.0.0.1:$port", model = "fake-model")
        kb = open_kb(temp_config(summarizers = [s], summarizer = "fake", code_summarizer = "fake", judge = "fake", layers = Layer[]))
        add_papers!(kb, ["2609.00001"])
        piece(kind, text, sec) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, sec, kind == :heading ? 1 : 0, "")
        sections = [K.Section(1, 1, "1", "1. One", "1. One", 1, 1), K.Section(2, 1, "2", "2. Two", "2. Two", 1, 1),
                    K.Section(3, 1, "", "References", "References", 1, 1)]
        parsed(two) = K.ParsedPaper(1, [piece(:heading, "1. One", 1), piece(:paragraph, repeat("First words. ", 30), 1),
                                        piece(:heading, "2. Two", 2), piece(:paragraph, two, 2),
                                        piece(:heading, "References", 3), piece(:reference, "A. Author 2020", 3)], sections)
        K.store_parse!(kb, "2609.00001", parsed(repeat("Second words. ", 30)))

        @test summarize_paper!(kb, s, "2609.00001") == 3   # two sections and the paper; not References
        @test calls[] == 3
        @test summarize_paper!(kb, s, "2609.00001") == 0   # nothing changed, nothing sent
        @test calls[] == 3
        ss = summaries(kb, "2609.00001")
        @test [x.unit for x in ss] == ["p:2609.00001", "s:2609.00001:1", "s:2609.00001:2"]
        @test startswith(ss[1].text, "Paper summary") && ss[2].section == "1. One" && ss[2].input_tokens == 10

        # A changed section is rewritten, and so is the paper summary that reads it.
        K.store_parse!(kb, "2609.00001", parsed(repeat("Different words. ", 30)))
        @test summarize_paper!(kb, s, "2609.00001") == 2

        # Sections that swap numbers keep their summaries: only the paper's, whose input order changed, is asked for.
        swapped = [K.Section(1, 1, "2", "2. Two", "2. Two", 1, 1), K.Section(2, 1, "1", "1. One", "1. One", 1, 1),
                   K.Section(3, 1, "", "References", "References", 1, 1)]
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [piece(:heading, "2. Two", 1), piece(:paragraph, repeat("Different words. ", 30), 1),
                                                           piece(:heading, "1. One", 2), piece(:paragraph, repeat("First words. ", 30), 2),
                                                           piece(:heading, "References", 3), piece(:reference, "A. Author 2020", 3)], swapped))
        before_swap = calls[]
        @test summarize_paper!(kb, s, "2609.00001") == 1 && calls[] == before_swap + 1

        us = K.units(kb, Layer(; name = "t", model = "m", unit = :section, source = "fake"), "2609.00001")
        @test length(us) == 2 && all(u -> occursin("Summary of a section", u.text), us)
        @test only(K.units(kb, Layer(; name = "t", model = "m", unit = :paper, source = "fake"), "2609.00001")).key == "p:2609.00001"

        # A classification is stored whole; the record takes the category, authors and year it lacked.
        c = classify!(kb, "2609.00001"; summarizer = "fake")
        @test c["methods"] == ["agent-based search"] && classification(kb, "2609.00001")["relevance"] == 2
        p = K.paper_row(kb, "2609.00001")
        @test p.primary_category == "cs.MA" && K.json_list(p.authors) == ["Ada Lovelace"] && p.published == "1999"
        data = K.paper_json(K.site_paper(kb, "2609.00001"; related = false))
        @test any(r -> r["label"] == "Relevance" && startswith(r["value"], "2 of 3, related"), data["classification"])
        # A section's text is sent when it is opened, not carried in the page's data.
        @test data["sections"][1]["text"] == "Full text, p. 1" && !occursin("Different words.", K.JSON.json(data))
        st = K.section_text_json(kb, "2609.00001", 1)
        @test [b["kind"] for b in st["blocks"] if b["kind"] != "heading"] == ["paragraph"] &&
              startswith(only(b for b in st["blocks"] if b["kind"] == "paragraph")["text"], "Different words.")
        @test st["pdf"] && all(b -> b["page"] isa Integer && length(b["box"]) == 4, st["blocks"])
        # A related codebase links to its page in the code section, a related paper to its own.
        sp = K.site_paper(kb, "2609.00001"; related = false)
        near = [(; doc_id = "code-demo", title = "Demo", score = 0.9), (; doc_id = "2609.00002", title = "Other", score = 0.8)]
        related = K.paper_json(K.SitePaper((f == :related ? near : getfield(sp, f) for f in fieldnames(K.SitePaper))...))["related"]
        @test [(r["slug"], r["page"]) for r in related] == [("code-demo", "code/code-demo/"), ("2609-00002", "papers/2609-00002")]
        @test occursin("Methods: agent-based search", K.format_classification(c))

        # A codebase: directories are summarized from what they hold, and adding a file (which shifts
        # every section number) reuses what was written instead of asking again.
        repo = mktempdir()
        mkpath(joinpath(repo, "src"))
        write(joinpath(repo, "src", "long.jl"), "\"Adds.\"\nadd(a, b) = a + b\n" * repeat("# more explanation of adding\n", 20))
        write(joinpath(repo, "src", "tiny.jl"), "x = 1\n")
        cid = add_codebase!(kb, repo; name = "Repo")
        ingest_summaries(id) = (K.parse_code!(kb, id); summarize_paper!(kb, s, id))
        @test ingest_summaries(cid) == 3                          # long.jl, src/, the project; tiny.jl is too short
        src_summary = only(x for x in summaries(kb, cid) if x.section == "src/")
        write(joinpath(repo, "a.jl"), "b = 2\n")                 # sorts first: every number shifts
        before_add = calls[]
        ingest_summaries(cid)
        @test calls[] == before_add                               # everything reused
        @test only(x for x in summaries(kb, cid) if x.section == "src/").text == src_summary.text
        @test [x.section for x in summaries(kb, cid) if x.section != "(paper)"] |> sort == ["src/", "src/long.jl"]

        # Ingesting classifies what it reads, once; a classifier that fails leaves the reading standing.
        r = only(ingest!(kb, [cid]))
        @test r.ok && r.classified && classification(kb, cid)["relevance"] == 2 && occursin(", classified", K.format_ingest([r]))
        before = calls[]
        @test !only(ingest!(kb, [cid])).classified && calls[] == before
        @test !only(ingest!(kb, [add_codebase!(kb, mktempdir(); name = "Other")]; classify = false)).classified
        broken_port = 18000 + rand(0:999)
        broken = HTTP.serve!(req -> HTTP.URI(req.target).path == "/models" ? HTTP.Response(200, "{}") : HTTP.Response(500, "down"),
                             "127.0.0.1", broken_port)
        try
            b = Summarizer(; name = "broken", url = "http://127.0.0.1:$broken_port", model = "m")
            kb2 = open_kb(temp_config(summarizers = [b], summarizer = "broken", code_summarizer = "broken", judge = "broken", layers = Layer[]))
            r = only(ingest!(kb2, [add_codebase!(kb2, repo; name = "Repo")]))
            @test r.ok && r.parsed && !r.classified && occursin("classifier", r.error) && classification(kb2, r.id) === nothing
            close(kb2)
        finally
            close(broken)
        end

        # Probe questions are written once per seed and stored; asking again sends nothing.
        before = calls[]
        qs = probe_questions(kb, s, ["2609.00001"])      # no abstract recorded, so only a specific one
        @test [q.kind for q in qs] == [:specific] && calls[] == before + 1
        @test probe_questions(kb, s, ["2609.00001"]) == qs && calls[] == before + 1
        @test length(probe_questions(kb, s, ["2609.00001"]; seed = 2)) == 1 && calls[] == before + 2
        close(kb)
    finally
        close(server)
    end
    @test_throws ErrorException validate_layers = K.validate(Config(; layers = [Layer(; name = "x", model = "m", unit = :chunk, source = "deepseek-flash")]))
end

@zset "agents confined" begin
    home = realpath(mktempdir())
    cfg = joinpath(home, "conf", "config.toml")
    mkpath(dirname(cfg))
    write(cfg, """
        data_dir = "$(joinpath(home, "data"))"
        [[layers]]
        name = "remote"
        model = "m"
        unit = "chunk"
        url = "https://embed.example.org"
        key = "file:$(joinpath(home, "keys", "embed"))"
        [shared]
        github_app = { client_id = "a", private_key = "$(joinpath(home, "keys", "app.pem"))" }
        """)
    write(K.settings_path(cfg), "[[shared.providers]]\nname = \"Campus\"\nissuer = \"https://id.example.org\"\n" *
                                "client_id = \"c\"\nclient_secret = \"file:$(joinpath(home, "keys", "oidc"))\"\n")
    c = K.load_config(cfg)
    keys = K.key_files(c; path = cfg)
    @test all(in(keys), joinpath.(home, "keys", ["embed", "oidc", "app.pem"]))          # from the file and its settings
    policy = K.confine_policy(c, joinpath(home, "kaimon-cache"); path = cfg)
    denied = Set(chopprefix(l, "deny ") for l in split(policy, '\n') if startswith(l, "deny "))
    @test dirname(cfg) in denied && c.data_dir in denied && K.backup_dir(c) in denied && K.agents_dir() in denied
    @test joinpath(home, "kaimon-cache") in denied && joinpath(home, "keys", "oidc") in denied
    @test joinpath(homedir(), ".ssh") in denied
    @test isempty(K.confinement_env(K.Config(; shared = K.SharedConfig(; confine_agents = false)), nothing))
    @test K.load_config(cfg).shared.confine_agents                                    # on unless turned off
    @test K.shared_config(Dict()).offer_notifications && !K.shared_config(Dict("offer_notifications" => false)).offer_notifications
    Sys.islinux() || @test isempty(@test_logs (:warn, r"not confined") K.confinement_env(c, nothing))

    # An agent reads what its folder links to, and its file tools stay in its folder.
    dir = mkpath(joinpath(home, "agent"))
    pdf = joinpath(home, "data", "paper.pdf")
    mkpath(dirname(pdf)); touch(pdf)
    symlink(pdf, joinpath(dir, "paper.pdf"))
    symlink(joinpath(home, "gone"), joinpath(dir, "dangling"))
    touch(joinpath(dir, "notes.md"))
    @test K.agent_reads(dir) == [realpath(pdf)]
    @test K.file_tools(dir) == ["Read(/$dir/**)", "Write(/$dir/**)", "Edit(/$dir/**)"]
end

@zset "tools" begin
    G = K.kaimon().KaimonGate
    empty!(K.JOBS)
    K.AUTOSYNC[] = false
    tools = create_tools(G.GateTool)
    @test Set(t.name for t in tools) ==
          Set(["search", "paper", "read", "figures", "figure", "page", "references", "similar", "ingest", "add_pdf", "ingest_code", "papers", "records", "status", "daily", "sync", "publish", "job_status",
               "notebooks", "project_chat", "project_say",
               "projects", "tasks", "task", "next_task", "plan", "task_update", "task_note", "task_note_edit", "task_diff", "task_link", "project_create", "project_codebase", "library", "library_add", "project_focus", "milestones",
               "milestone_create", "milestone_update", "milestone_activate", "milestone_done", "task_wait", "task_search", "task_match", "task_status", "task_attach", "media_upload", "media", "task_note_remove",
               "findings", "finding", "finding_draft", "finding_update", "finding_comment", "finding_evidence", "ingest_history"])
    # Each says what it needs over /mcp; those that read the service's own disk are offered no one there.
    @test all(t -> t.need === nothing || t.need in K.PERMISSION_NAMES, K.TOOLS[])
    # Each permission is in one group of those the forms choose them by, with what it allows.
    grouped = [p for (_, ps) in K.PERMISSION_GROUPS for p in ps]
    @test sort(grouped) == sort(K.PERMISSION_NAMES)
    @test all(g -> all(p -> !isempty(p["description"]), g["permissions"]), K.permission_groups_json())
    @test [t.name for t in K.TOOLS[] if t.need === nothing] == ["add_pdf", "ingest_code"]
    # What an agent sees: every tool needs a description, and optional parameters must be keywords.
    for t in tools
        meta = G._reflect_tool(t)
        @test length(meta["description"]) > 40
        # Optional positionals bind from the front, so a caller could not skip one.
        @test all(a -> a["required"] || a["is_kwarg"], meta["arguments"])
    end
    search_args = Dict(a["name"] => a for a in G._reflect_tool(only(t for t in tools if t.name == "search"))["arguments"])
    @test search_args["query"]["required"] == true && search_args["limit"]["required"] == false
    K._KB[] = open_kb(temp_config())
    try
        # The shared knowledge base is exported by a name people do not give their own.
        @test K.default_kb() === K.kb() === K._KB[] && :default_kb in names(K) && !(:kb in names(K))
        add_papers!(K._KB[], ["2609.00001"])
        tool(name) = only(t for t in tools if t.name == name).handler
        @test occursin("1 recorded", tool("status")())
        @test occursin("2609.00001", tool("papers")())
        @test occursin("not parsed", tool("paper")("2609.00001"))
        @test occursin("No jobs", tool("job_status")())
    finally
        K.shutdown()
    end
end

@zset "MCP through the service's Kaimon" begin
    HTTP, JSON = K.HTTP, K.JSON
    sh = shared_config(kaimon_port = 0)
    kb = open_kb(temp_config(shared = sh))
    K.ensure_roles!(kb)
    boss = K.sign_in!(kb, sh, "Campus", "b"; email = "boss@example.org", verified = true)
    K.invite!(kb, "reader@example.org"; roles = ["Reader"], by = boss)
    K.invite!(kb, "curator@example.org"; roles = ["Curator"], by = boss)
    reader = K.sign_in!(kb, sh, "Campus", "r"; email = "reader@example.org", verified = true)
    curator = K.sign_in!(kb, sh, "Campus", "c"; email = "curator@example.org", verified = true)

    # Its own directories and configuration, with a key kept from one run to the next.
    e = K.prepare_embedded(kb.config)
    cfg = JSON.parsefile(joinpath(e.config_dir, "config.json"))
    @test cfg["mode"] == "strict" && cfg["api_keys"] == [e.key] && cfg["allowed_ips"] == ["127.0.0.1", "::1"]
    @test filemode(joinpath(e.config_dir, "config.json")) & 0o077 == 0 && filemode(e.cache_dir) & 0o077 == 0
    @test K.prepare_embedded(kb.config).key == e.key
    @test K.socket_dir_fits(e.cache_dir)
    # The sessions earlier runs registered are forgotten before it starts; the rest of its cache is kept.
    mkpath(joinpath(e.cache_dir, "sock"))
    write(joinpath(e.cache_dir, "sock", "old-session.json"), "{}")
    write(joinpath(e.cache_dir, "kaimon.db"), "")
    K.clear_embedded_sessions!(e)
    @test !ispath(joinpath(e.cache_dir, "sock")) && isfile(joinpath(e.cache_dir, "kaimon.db"))
    deep = K.Config(; data_dir = "/srv/" * repeat("deep/", 20))
    @test startswith(K.embedded_dirs(deep)[2], "/tmp/kbk-") && K.embedded_dirs(deep)[1] == deep.data_dir * "kaimon"
    env = K.embedded_env(e)
    @test env["KAIMON_RESTRICTED"] == "1" && env["KAIMON_CACHE_DIR"] == e.cache_dir && !haskey(env, "JULIA_LOAD_PATH")

    # One left running by an earlier run is stopped before another starts; a process that has since
    # taken its number is not.
    looks_like(port) = run(`bash -c "exec -a 'julia -m Kaimon --headless --port $port' sleep 60"`; wait = false)
    stale, other = looks_like(e.port), run(`sleep 60`; wait = false)
    sleep(0.5)
    @test K.is_embedded_kaimon(getpid(stale), e.port) && !K.is_embedded_kaimon(getpid(stale), e.port + 1)
    write(K.embedded_pid_file(e), string(getpid(stale)))
    K.reap_stale_embedded!(e)
    @test timedwait(() -> process_exited(stale), 5) == :ok && !isfile(K.embedded_pid_file(e))
    write(K.embedded_pid_file(e), string(getpid(other)))
    K.reap_stale_embedded!(e)
    @test !process_exited(other) && !isfile(K.embedded_pid_file(e))
    kill(other)

    # Each token's tools follow its permissions; the tools that read the service's disk are no one's.
    rt = K.create_token!(kb, reader; name = "claude").token
    ct = K.create_token!(kb, curator; name = "claude").token
    narrow = K.create_token!(kb, curator; name = "read only", permissions = ["read"]).token
    @test K.mcp_tools(K.token_caller(kb, rt)) == ["zemi.$t" for t in ("daily", "figure", "figures", "finding", "findings", "library", "media", "milestones", "page", "paper", "papers", "project_chat", "projects", "read", "records", "references", "search",
                                                                          "similar", "status", "task", "task_diff", "task_match", "task_search", "task_status", "task_wait", "tasks")]
    @test "zemi.ingest" in K.mcp_tools(K.token_caller(kb, ct)) && "zemi.job_status" in K.mcp_tools(K.token_caller(kb, ct))
    @test K.mcp_tools(K.token_caller(kb, narrow)) == ["zemi.$t" for t in ("daily", "figure", "figures", "page", "paper", "papers", "read", "records", "references", "search", "similar", "status")]
    @test "zemi.plan" in K.mcp_tools(K.token_caller(kb, ct)) && !("zemi.plan" in K.mcp_tools(K.token_caller(kb, rt)))
    @test !any(t -> occursin(r"add_pdf|ingest_code", t), K.mcp_tools(K.local_caller(kb)))

    # A stand-in for the service's Kaimon, which records what reaches it. Each session it opens has an
    # id of its own; ending one answers `ends[]` (Kaimon may refuse it and keep the session).
    seen = HTTP.Request[]
    opened = Ref(0)
    ends = Ref(200)
    port = 19000 + rand(0:999)
    up = HTTP.serve!("127.0.0.1", port) do r
        push!(seen, r)
        sid = HTTP.header(r, "Mcp-Session-Id", "")
        r.method == "DELETE" && return HTTP.Response(ends[])
        occursin("leaky", String(copy(r.body))) &&
            return HTTP.Response(200, ["Content-Type" => "text/event-stream"],
                "data: " * JSON.json(Dict("jsonrpc" => "2.0", "id" => 1, "result" => Dict("content" => [Dict("type" => "text",
                    "text" => "Knowledge base at /Users/someone/.local/share/kb/kb.sqlite3\nOllama $(kb.config.ollama_url): up\n" *
                              "failed in /home/svc/src/ingest.jl:12, see http://127.0.0.1:9999/x")]))) * "\n\n")
        if occursin("slow", String(copy(r.body)))
            parts = ["data: " * JSON.json(Dict("jsonrpc" => "2.0", "method" => "notifications/progress", "params" => Dict("message" => "Waiting"))) * "\n\n",
                     "data: " * JSON.json(Dict("jsonrpc" => "2.0", "id" => 1, "result" => Dict("content" => [Dict("type" => "text", "text" => "done")]))) * "\n\n"]
            sent = Ref(0)
            return HTTP.Response(200, ["Content-Type" => "text/event-stream"], HTTP.CallbackBody(dst -> begin
                (sent[] += 1) > 2 && return 0
                sent[] == 2 && sleep(3)
                d = Vector{UInt8}(parts[sent[]]); copyto!(dst, 1, d, 1, length(d)); length(d)
            end, () -> nothing))
        end
        occursin("initialize", String(copy(r.body))) &&
            return HTTP.Response(200, ["Content-Type" => "text/event-stream", "Mcp-Session-Id" => "s-$(opened[] += 1)"],
                """data: {"jsonrpc":"2.0","method":"notifications/tools/list_changed"}\n\ndata: {"jsonrpc":"2.0","id":1,"result":{"capabilities":{},"instructions":"Use the Julia REPL."}}\n\n""")
        # Like Kaimon, it lists only the tools a request names as allowed.
        occursin("tools/list", String(copy(r.body))) && occursin("zemi.status", HTTP.header(r, "X-Kaimon-Allowed-Tools", "")) &&
            return HTTP.Response(200, ["Content-Type" => "application/json", "Mcp-Session-Id" => sid],
                                 """{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"zemi.status"}]}}""")
        HTTP.Response(200, ["Content-Type" => "application/json", "Mcp-Session-Id" => sid], """{"jsonrpc":"2.0","id":1,"result":{}}""")
    end
    stand_in = K.EmbeddedKaimon(; port, key = "kaimon_k", config_dir = e.config_dir, cache_dir = e.cache_dir)
    rpc(method; id = 1, params = Dict()) = JSON.json(Dict("jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params))
    # An answer's body: an event stream comes as it arrives, read here in the chunks the server would write.
    function chunks(r)
        r.body isa HTTP.CallbackBody || return [String(copy(r.body))]
        out, buf = String[], Vector{UInt8}(undef, 4096)
        while (n = r.body.read_cb(buf)) > 0
            push!(out, String(buf[1:n]))
        end
        r.body.close_cb()
        return out
    end
    text(r) = join(chunks(r))
    # The body as a server reads it off the socket: bytes of its own.
    post(body; token = ct, sid = "", headers = Pair{String,String}[], upstream = stand_in) =
        K.mcp_response(kb, HTTP.Request("POST", "/mcp", [["Authorization" => "Bearer $token"]; (isempty(sid) ? [] : ["Mcp-Session-Id" => sid]); headers],
                                        Vector{UInt8}(body)); upstream)
    open_session(token) = HTTP.header(post(rpc("initialize"; params = Dict("protocolVersion" => "2025-06-18")); token), "Mcp-Session-Id")
    close_session(token, sid) = K.mcp_response(kb, HTTP.Request("DELETE", "/mcp", ["Authorization" => "Bearer $token", "Mcp-Session-Id" => sid]);
                                               upstream = stand_in)
    empty!(K.MCP_CALLERS)
    try
        @test K.mcp_response(kb, HTTP.Request("POST", "/mcp", [], rpc("tools/list")); upstream = stand_in).status == 401
        @test post(rpc("tools/list"); token = "zemi_nope").status == 401
        @test post(rpc("tools/list"); upstream = nothing).status == 503
        @test K.mcp_response(kb, HTTP.Request("GET", "/mcp", ["Authorization" => "Bearer $ct"]); upstream = stand_in).status == 405
        @test post("[1, 2]").status == 400
        @test JSON.parse(String(post(rpc("ping"; id = 7)).body)) == Dict("jsonrpc" => "2.0", "id" => 7, "result" => Dict())
        @test JSON.parse(String(post(rpc("resources/list")).body))["error"]["code"] == -32601
        @test post(JSON.json(Dict("jsonrpc" => "2.0", "method" => "notifications/progress"))).status == 202
        # Nothing but opening a session goes on without one this token's holder opened: none at all,
        # or one made up (as after a restart, when none are known), is refused before Kaimon sees it.
        @test post(rpc("tools/list")).status == 400
        @test post(rpc("tools/call"; params = Dict("name" => "zemi.task_attach", "arguments" => Dict("ref" => "X-1", "path" => "~/.ssh/id_ed25519")));
                   sid = "s-made-up").status == 404
        @test isempty(seen)                                                    # none of those reached it

        # Clients are told what the knowledge base's tools are for, not what Kaimon is.
        r = post(rpc("initialize"; params = Dict("protocolVersion" => "2025-06-18")))
        events = [JSON.parse(l[7:end]) for l in split(text(r), '\n') if startswith(l, "data: ")]
        @test length(events) == 2 && events[2]["result"]["instructions"] == K.MCP_INSTRUCTIONS
        @test events[1]["method"] == "notifications/tools/list_changed" && HTTP.header(r, "Content-Type") == "text/event-stream"
        @test JSON.parse(String(K.rewrite_messages(K.with_instructions, Vector{UInt8}("""{"id":1,"result":{"capabilities":{}}}"""),
                                                   "application/json")))["result"]["instructions"] == K.MCP_INSTRUCTIONS
        # And the service's icon and web page, in the server's details, which clients show the connection with.
        info = events[2]["result"]["serverInfo"]
        @test [i["sizes"] for i in info["icons"]] == [["64x64"], ["256x256"]] && startswith(info["icons"][1]["src"], "data:image/png;base64,")
        @test info["icons"][2]["src"] == "http://127.0.0.1:8800/apple-touch-icon.png"
        @test info["websiteUrl"] == "http://127.0.0.1:8800"
        s1 = HTTP.header(r, "Mcp-Session-Id")
        @test s1 == "s-1" && K.session_owner(s1).email == "curator@example.org"
        empty!(seen)

        # Passed on with the service's key and the caller's tools, and none of the client's credentials.
        r = post(rpc("tools/list"); sid = s1, headers = ["Origin" => "https://evil.example", "X-Kaimon-Allowed-Tools" => "ex",
                                                          "X-Kaimon-Agent-Id" => "zemi-chat-c1", "Cookie" => "kb_session=x"])
        @test r.status == 200 && HTTP.header(r, "Mcp-Session-Id") == s1
        got = only(seen)
        @test HTTP.header(got, "Authorization") == "Bearer kaimon_k" && HTTP.header(got, "Mcp-Session-Id") == s1
        @test split(HTTP.header(got, "X-Kaimon-Allowed-Tools"), ',') == K.mcp_tools(K.token_caller(kb, ct))
        @test !HTTP.hasheader(got, "Origin") && !HTTP.hasheader(got, "Cookie") && !HTTP.hasheader(got, "X-Kaimon-Agent-Id") && got.target == "/mcp"
        @test JSON.parse(String(copy(got.body)))["method"] == "tools/list"
        empty!(seen)

        # A tool's answer comes back without the serving machine's paths and service addresses.
        r = post(rpc("tools/call"; params = Dict("name" => "zemi.status", "arguments" => Dict("leaky" => true))); sid = s1)
        said = JSON.parse(text(r)[7:end])["result"]["content"][1]["text"]
        @test said == "Knowledge base at [path]\nOllama [embedding service]: up\nfailed in [path], see [local service]"
        empty!(seen)

        # A tool's progress reaches the client while it runs, ahead of its answer.
        t0 = time()
        r = post(rpc("tools/call"; params = Dict("name" => "zemi.task_wait", "arguments" => Dict("slow" => true))); sid = s1)
        @test time() - t0 < 2.0                                    # the answer comes 3 s after the progress
        got = chunks(r)
        @test occursin("notifications/progress", first(got)) && occursin("\"done\"", last(got)) && length(got) == 2
        empty!(seen)

        # A session is its opener's token's: the tools learn from it whom an agent works for (nothing
        # in the call says), and another token, even of the same person, cannot use it.
        post(rpc("tools/call"; params = Dict("name" => "zemi.plan", "arguments" => Dict("project" => "X", "title" => "t"))); sid = s1)
        @test !haskey(JSON.parse(String(copy(only(seen).body)))["params"]["arguments"], "by")
        empty!(seen)
        @test post(rpc("tools/list"); token = rt, sid = s1).status == 404 && isempty(seen)
        @test post(rpc("tools/list"); token = narrow, sid = s1).status == 404 && isempty(seen)
        task_local_storage(:gate_caller, s1) do
            @test K.mcp_person() == "curator@example.org"
        end
        # Ending a session Kaimon keeps leaves it its opener's; one Kaimon ends is forgotten.
        ends[] = 405
        close_session(ct, s1)
        @test K.session_owner(s1).email == "curator@example.org"
        ends[] = 200
        close_session(ct, s1)
        @test !haskey(K.MCP_CALLERS, s1)
        @test post(rpc("tools/list"); sid = s1).status == 404
        empty!(seen)

        # A call to a tool the token does not allow stops here; both are in the audit log.
        sr = open_session(rt)
        empty!(seen)
        r = post(rpc("tools/call"; params = Dict("name" => "zemi_ingest", "arguments" => Dict())); token = rt, sid = sr)
        @test occursin("not among your tools", JSON.parse(String(r.body))["error"]["message"]) && isempty(seen)
        @test post(rpc("tools/call"; params = Dict("name" => "zemi.search", "arguments" => Dict())); token = rt, sid = sr).status == 200
        @test length(seen) == 1
        log = filter(a -> a.action == "mcp.tool", K.audit_log(kb))
        @test [(a.target, a.detail["allowed"]) for a in log][1:2] == [("zemi.search", true), ("zemi_ingest", false)]

        # Kaimon serves the tools once a session it opens lists them.
        @test K.serves_tools(stand_in)
        empty!(seen)

        # Reached through the service, in shared mode only, once its Kaimon serves the tools; while the
        # service starts, a call waits for it rather than being refused.
        K.EMBEDDED[] = stand_in
        @test K.respond_shared(kb, HTTP.Request("POST", "/mcp", ["Authorization" => "Bearer $rt", "Mcp-Session-Id" => sr], rpc("tools/list"))).status == 503
        K.STARTING[] = true
        waiting = Threads.@spawn K.respond_shared(kb, HTTP.Request("POST", "/mcp", ["Authorization" => "Bearer $rt", "Mcp-Session-Id" => sr], rpc("tools/list")))
        sleep(1)
        @test !istaskdone(waiting)
        K.MCP_SERVING[] = true; K.STARTING[] = false
        @test fetch(waiting).status == 200
        @test K.respond_shared(kb, HTTP.Request("POST", "/mcp", ["Authorization" => "Bearer $rt", "Mcp-Session-Id" => sr], rpc("tools/list"))).status == 200
        @test K.respond_service(kb, HTTP.Request("POST", "/mcp", ["Cookie" => "$(K.local_cookie())=$(K.local_key(kb.config))"], rpc("tools/list")); shared = false).status == 405
    finally
        K.EMBEDDED[] = nothing
        K.MCP_SERVING[] = false; K.STARTING[] = false
        close(up)
        close(kb)
        # A temporary data directory's path is too long for sockets, so its cache went to /tmp.
        startswith(e.cache_dir, "/tmp/kbk-") && rm(e.cache_dir; recursive = true, force = true)
    end
end

@zset "OAuth for MCP clients" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config(; shared = shared_config()))
    K.ensure_roles!(kb)
    sh = kb.config.shared
    boss = K.sign_in!(kb, sh, "Campus", "u1"; email = "boss@example.org", verified = true, name = "The Boss")
    serve(method, target; headers = Pair{String,String}[], body = "") =
        K.respond_service(kb, HTTP.Request(method, target, headers, body); shared = true)
    js(r) = K.JSON.parse(String(r.body))
    location(r) = HTTP.header(r, "Location")
    # Discovery: /mcp says where to learn how to sign in, and that names the endpoints.
    r = serve("POST", "/mcp")
    @test r.status == 401 &&
          occursin("resource_metadata=\"http://127.0.0.1:8800/.well-known/oauth-protected-resource/mcp\"", HTTP.header(r, "WWW-Authenticate"))
    @test js(serve("GET", "/.well-known/oauth-protected-resource/mcp"))["authorization_servers"] == ["http://127.0.0.1:8800"]
    meta = js(serve("GET", "/.well-known/oauth-authorization-server"))
    @test meta["token_endpoint"] == "http://127.0.0.1:8800/oauth/token" && meta["code_challenge_methods_supported"] == ["S256"]
    # A client registers its addresses: https to the MCP clients people connect, or http back to this
    # machine. Anyone may register one and name it anything, so no other site gets codes.
    @test serve("POST", "/oauth/register"; body = K.JSON.json(Dict("redirect_uris" => ["http://elsewhere.example/cb"]))).status == 400
    @test serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "Claude",
                                                                  "redirect_uris" => ["https://elsewhere.example/cb"]))).status == 400
    @test serve("POST", "/oauth/register"; body = K.JSON.json(Dict("redirect_uris" => ["http://localhost:4567/callback"]))).status == 201
    # An editor asks for its own site's addresses beside this machine's: those are left out, and
    # the registration lists what is kept.
    editor = ["https://insiders.vscode.dev/redirect", "https://vscode.dev/redirect", "http://127.0.0.1/", "http://127.0.0.1:33418/"]
    r = serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "Editor", "redirect_uris" => editor)))
    @test r.status == 201 && js(r)["redirect_uris"] == ["http://127.0.0.1/", "http://127.0.0.1:33418/"]
    ed = js(r)["client_id"]
    ask(uri) = serve("GET", "/oauth/authorize?" * HTTP.escapeuri(["response_type" => "code", "client_id" => ed, "redirect_uri" => uri,
        "code_challenge" => K.pkce_challenge("v"^43), "code_challenge_method" => "S256"]))
    @test ask("https://vscode.dev/redirect").status == 400                 # left out, so never registered
    @test ask("http://127.0.0.1:33418/").status == 302
    # Back to this machine on whatever port is free: the port is not part of the match (RFC 8252).
    @test ask("http://127.0.0.1:50123/").status == 302
    @test ask("http://localhost:33418/").status == 400                    # another host
    @test ask("http://127.0.0.1:33418/elsewhere").status == 400           # another path
    back = "https://claude.ai/api/mcp/auth_callback"
    reg = serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "Claude", "redirect_uris" => [back])))
    @test reg.status == 201
    client = js(reg)["client_id"]
    verifier = "a-verifier-long-enough-for-pkce-0123456789abcdef"
    P = ["response_type" => "code", "client_id" => client, "redirect_uri" => back, "state" => "s1",
         "code_challenge" => K.pkce_challenge(verifier), "code_challenge_method" => "S256"]
    q = HTTP.escapeuri(P)
    @test serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:2]; "redirect_uri" => "https://elsewhere.example/cb"])).status == 400
    @test startswith(location(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:4]; "code_challenge" => "x"]))), "$back?error=invalid_request")
    # Signed out: to signing in, and back here after.
    r = serve("GET", "/oauth/authorize?$q")
    @test r.status == 302 && startswith(location(r), "/auth/sign-in?return_to=%2Foauth%2Fauthorize")
    # Signed in: the page to approve it, which alone can approve it.
    ck = ["Cookie" => "kb_session=$(K.start_session!(kb, boss, sh))"]
    page = String(serve("GET", "/oauth/authorize?$q"; headers = ck).body)
    @test occursin("Connect Claude", page) && occursin("The Boss", page) && occursin(r"sent back to\s+<b>claude.ai</b>", page)
    # Not while viewing as someone: a client connected then would act for them.
    viewing = K.start_session!(kb, boss, sh)
    K.view_as!(kb, viewing, K.add_test_account!(kb, "Test Reader"; roles = ["Reader"]); caller = K.session_caller(kb, viewing))
    r = serve("GET", "/oauth/authorize?$q"; headers = ["Cookie" => "kb_session=$viewing"])
    @test r.status == 403 && occursin("Stop viewing as", String(r.body))
    r = serve("POST", "/oauth/authorize"; headers = ["Cookie" => "kb_session=$viewing", "Content-Type" => "application/x-www-form-urlencoded"],
              body = HTTP.escapeuri([P; "decision" => "allow"]))
    @test r.status == 403 && occursin("Stop viewing as", String(r.body))
    key = match(r"name=\"form_key\" value=\"([^\"]+)\"", page)[1]
    post(extra...) = serve("POST", "/oauth/authorize"; headers = [ck; "Content-Type" => "application/x-www-form-urlencoded"],
                           body = HTTP.escapeuri([P; collect(extra)]))
    @test post("form_key" => "forged", "decision" => "allow").status == 403
    @test location(post("form_key" => key, "decision" => "deny")) == "$back?error=access_denied&state=s1"
    r = post("form_key" => key, "decision" => "allow")
    code = HTTP.queryparams(HTTP.URI(location(r)))["code"]
    @test startswith(location(r), back) && HTTP.queryparams(HTTP.URI(location(r)))["state"] == "s1"
    # The code, with its verifier, for a token acting for the person; good once.
    token(form) = serve("POST", "/oauth/token"; headers = ["Content-Type" => "application/x-www-form-urlencoded"], body = HTTP.escapeuri(form))
    exchange = ["grant_type" => "authorization_code", "code" => code, "client_id" => client, "redirect_uri" => back]
    bad = token([exchange; "code_verifier" => "wrong"])
    @test bad.status == 400 && js(bad)["error"] == "invalid_grant"
    code = HTTP.queryparams(HTTP.URI(location(post("form_key" => key, "decision" => "allow"))))["code"]
    exchange[2] = "code" => code
    got = js(token([exchange; "code_verifier" => verifier]))
    @test got["token_type"] == "Bearer" && got["expires_in"] == 3600
    @test token([exchange; "code_verifier" => verifier]).status == 400                       # the code is used
    @test K.token_caller(kb, got["access_token"]; mcp = true).user_id == boss
    @test serve("POST", "/mcp"; headers = ["Authorization" => "Bearer $(got["access_token"])"]).status == 503   # past the sign-in; no Kaimon here
    # It is for /mcp: the rest of the API does not take it, whatever its holder may do.
    @test K.token_caller(kb, got["access_token"]) === K.ANONYMOUS
    @test serve("GET", "/api/admin/users"; headers = ["Authorization" => "Bearer $(got["access_token"])"]).status == 401
    t = only(filter(t -> t.name == "Claude (connected)", K.tokens(kb; uid = boss)))
    # Refreshing replaces both secrets; the old ones stop working.
    again = js(token(["grant_type" => "refresh_token", "refresh_token" => got["refresh_token"], "client_id" => client]))
    @test K.token_caller(kb, again["access_token"]; mcp = true).user_id == boss && K.token_caller(kb, got["access_token"]; mcp = true) === K.ANONYMOUS
    @test token(["grant_type" => "refresh_token", "refresh_token" => got["refresh_token"], "client_id" => client]).status == 400
    @test length(filter(t -> t.name == "Claude (connected)", K.tokens(kb; uid = boss))) == 1     # still one connection
    # Revoked under the person's tokens: no more refreshing.
    K.revoke_token!(kb, t.id)
    @test js(token(["grant_type" => "refresh_token", "refresh_token" => again["refresh_token"], "client_id" => client]))["error"] == "invalid_grant"
    close(kb)
end
