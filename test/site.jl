# The site: setting a knowledge base up, its look, its build, its routes and requests.
# Each testset is a statement of the file (see runtests.jl).

@zset "setting up a new knowledge base" begin
    HTTP, JSON = K.HTTP, K.JSON
    dir = mktempdir()
    cfg = joinpath(dir, "config", "config.toml")
    withenv("ZEMI_CONFIG" => cfg, "XDG_DATA_HOME" => joinpath(dir, "share")) do
        kb = open_kb(K.load_config())
        call(method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                              body === nothing ? UInt8[] : JSON.json(body)), K.local_caller(kb));
                                                (r.status, JSON.parse(String(r.body))))
        empty!(K.SUMMARY_FAILURES)                              # (summaries other testsets failed)
        s, setup = call("GET", "/api/config/setup")
        @test s == 200 && setup["needed"] && any(c -> c["id"] == "q-bio.PE", setup["categories"]) && !isempty(setup["choice"]["models"])
        @test call("GET", "/api/config/setup?needed=1") == (200, Dict("needed" => true, "failing" => nothing))   # the front page's questions alone
        # How it is served, set in Kaimon's panel before anything else, leaves it to be set up.
        K.write_settings!(Dict{String,Any}("service" => Dict{String,Any}("dev" => true)); path = cfg)
        @test K.setup_needed(kb)
        answers = Dict("group" => Dict("name" => "Reef Ecology Lab", "field" => "coral reef ecology", "description" => "Reefs after bleaching.",
                                       "focus_areas" => [Dict("name" => "Recovery", "description" => "How reefs recover"), Dict("name" => " ", "description" => "")]),
                       "watch" => ["q-bio.PE", "nowhere.XX"], "contact" => "lab@example.org", "model" => Dict("id" => "opencode", "model" => "deepseek-v4.1-flash"),
                       "dataset" => Dict("mode" => "start", "store" => "dir:" * joinpath(dir, "dataset"), "stream" => "rowan"))
        @test_throws "A focus area needs a name" K.apply_setup!(kb, answers)
        answers["group"]["focus_areas"] = answers["group"]["focus_areas"][1:1]
        s, err = call("POST", "/api/config/setup", answers)
        @test s == 400 && occursin("nowhere.XX", err["error"]) && K.setup_needed(kb)          # nothing was written
        answers["watch"] = ["q-bio.PE"]
        @test call("POST", "/api/config/setup", answers) == (200, Dict("ok" => true, "job" => nothing))
        c = kb.config
        @test !K.setup_needed(kb) && c.group.name == "Reef Ecology Lab" && only(c.group.focus_areas).name == "Recovery"
        @test c.watch_categories == ["q-bio.PE"] && c.summarizer == c.judge == c.code_summarizer == "deepseek-v4.1-flash"
        @test (c.dataset.role, c.dataset.stream, c.dataset.store) == (:publish, "rowan", "dir:" * joinpath(dir, "dataset"))
        @test occursin("coral reef ecology", first(c.layers).query_prefix)     # nothing embedded yet: the layers follow the field
        @test K.load_config().group.name == "Reef Ecology Lab"                  # in the settings file
        # Run again: the models stay as they are unless chosen anew, a new field keeps the layers the
        # vectors were made with, and choosing to read alone leaves the dataset.
        K.save_settings!(kb, Dict("judge" => "opus-agent-pdf"))
        K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, kind) VALUES ('2609.00009', 'x', '2026-10-01', 'paper')")
        layer = first(kb.config.layers)
        K.execute!(kb, "INSERT INTO layers VALUES (?, ?, 'paper', 4, 'c', '2026-10-01')", (layer.name, layer.model))
        K.execute!(kb, "INSERT INTO embeddings VALUES (?, 'p:2609.00009', ?, 'x', 1, '2026-10-01')",
                   (layer.name, K.paper_id(kb, "2609.00009")))
        prefix = first(kb.config.layers).query_prefix
        again = merge(answers, Dict("group" => merge(answers["group"], Dict("field" => "marine biology")), "dataset" => Dict("mode" => "alone")))
        delete!(again, "model")
        K.apply_setup!(kb, again)
        @test kb.config.judge == "opus-agent-pdf" && kb.config.summarizer == "deepseek-v4.1-flash"
        @test first(kb.config.layers).query_prefix == prefix && kb.config.group.field == "marine biology"
        @test kb.config.dataset.role == :none
        @test K.current_choice(kb.config) == Dict("id" => "opencode", "model" => "deepseek-v4.1-flash", "url" => "")
        @test_throws "endpoint, its name" K.apply_setup!(kb, merge(again, Dict("dataset" => Dict("mode" => "start", "store" => "s3"))))
        # The models offered, and those made from the choice: a local one, another API with its key saved privately.
        models = setup["choice"]["models"]
        @test any(m -> m["id"] == "opus-agent-pdf" && m["agent"] && m["cost"] === nothing && m["place"] == "claude", models)
        @test any(m -> m["id"] == "opencode" && m["needs"] == "opencode" && m["place"] == "service", models)
        @test !any(m -> m["id"] == "opus-agent-code", models)                             # chosen with its reader
        @test Set(p["id"] for p in setup["choice"]["places"]) == Set(m["place"] for m in models)
        machine = setup["choice"]["machine"]
        @test machine["memory_gb"] > 0 && length(machine["local_models"]) == length(K.LOCAL_MODELS)
        @test count(m -> m["recommended"], machine["local_models"]) <= 1
        # An OpenCode key typed on the page is saved where every OpenCode summarizer finds it.
        @test K.opencode_source(cfg) == ""
        K.ZEN_MODELS[] = (; at = time(), models = [])                                     # Zen not asked
        typed = K.model_choice(c, Dict("id" => "opencode", "model" => "deepseek-v4-flash", "key" => " oc-1 "); config_dir = dirname(cfg))
        @test typed.summarizer == "deepseek-flash" && isempty(typed.summarizers) && K.opencode_source(cfg) == "saved"   # the one named for it
        other_zen = K.model_choice(c, Dict("id" => "opencode", "model" => "glm-5.3"); config_dir = dirname(cfg))
        @test other_zen.summarizer == "zen-glm-5.3" && only(other_zen.summarizers)["key"] == "opencode"
        # Models are tried on a section as papers' are summarized: the sample, with none here yet.
        @test last(K.try_sections(kb))["key"] == "sample" && occursin("breakpoint", K.try_section(kb, "sample").text)
        @test_throws "No section" K.try_section(kb, "nonsense")
        @test K.resolve_key("opencode", "test") == "oc-1" && filemode(K.opencode_key_file(cfg)) & 0o777 == 0o600
        # Choosing on the Configuration page: the summarizer, judge and code summarizer, and what it adds.
        s, chosen = call("POST", "/api/config/model", Dict("id" => "ollama", "model" => "qwen3:14b"))
        @test s == 200 && chosen["model"] == Dict("id" => "ollama", "model" => "qwen3:14b", "url" => "")
        @test kb.config.summarizer == kb.config.judge == kb.config.code_summarizer == "ollama-qwen3-14b"
        @test K.maybe_summarizer(kb.config, "opus-agent-pdf") !== nothing                     # added to, not replaced
        # Failures said plainly, and a summarizer that keeps failing noticed until it summarizes.
        s14 = K.summarizer(kb.config, "ollama-qwen3-14b")
        @test occursin("expired", K.plain_failure(ErrorException("Summarizer x answered HTTP 401: {\"code\":\"api_key_expired\"}"), s14))
        @test occursin("no model qwen3:14b", K.plain_failure(ErrorException("HTTP 404: model \"qwen3:14b\" not found"), s14))
    # A shorter timeout further down is named as it is, not as the five minutes Try waits.
    let m = K.plain_failure(ErrorException("agent_open timed out after 60s"), s14)
        @test occursin("60s", m) && !occursin("5 minutes", m)
    end
        @test K.summaries_failing(kb.config) === nothing
        K.note_summary!("ollama-qwen3-14b", ErrorException("HTTP 500: busy"))
        @test K.summaries_failing(kb.config) === nothing                                  # once is not yet failing
        foreach(_ -> K.note_summary!("ollama-qwen3-14b", ErrorException("HTTP 500: busy")), 1:2)
        @test K.summaries_failing(kb.config)["count"] == 3
        @test call("GET", "/api/config/setup?needed=1")[2]["failing"]["summarizer"] == "ollama-qwen3-14b"
        K.note_summary!("ollama-qwen3-14b")
        @test K.summaries_failing(kb.config) === nothing
        K.note_summary!("ollama-qwen3-14b", ErrorException("HTTP 401: unauthorized"))       # a refused key, at once
        @test K.summaries_failing(kb.config) !== nothing
        call("POST", "/api/config/model", Dict("id" => "opencode", "model" => "deepseek-v4.1-flash"))
        @test K.summaries_failing(kb.config) === nothing && kb.config.summarizer == "deepseek-v4.1-flash"
        # Pulling refuses a name that is not one, before asking anyone.
        @test_throws "Not a model's name" K.pull_model!(kb, "qwen3; rm -rf")
        agent = K.model_choice(c, Dict("id" => "opus-agent-pdf"); config_dir = dir)
        @test (agent.summarizer, agent.code) == ("opus-agent-pdf", "opus-agent-code")
        local_ = K.model_choice(c, Dict("id" => "ollama", "model" => "qwen3:32b"); config_dir = dir)
        @test local_.summarizer == "ollama-qwen3-32b" && only(local_.summarizers)["url"] == rstrip(c.ollama_url, '/') * "/v1"
        other = K.model_choice(c, Dict("id" => "custom", "url" => "https://api.example.org/v1", "model" => "Reader-2", "key" => "sk-1");
                               config_dir = joinpath(dir, "keys"))
        keyfile = only(other.summarizers)["key"][6:end]
        @test other.summarizer == "reader-2" && strip(read(keyfile, String)) == "sk-1" && filemode(keyfile) & 0o777 == 0o600
        @test_throws "address and model" K.model_choice(c, Dict("id" => "custom"); config_dir = dir)
        # Another agent Kaimon runs: its own default model or one named, for papers and codebases both,
        # reading as much of a paper as it takes in, found as it is chosen.
        codex = K.model_choice(c, Dict("id" => "codex"); config_dir = dir)
        @test (codex.summarizer, codex.code) == ("codex-agent", "codex-agent") &&
              only(codex.summarizers) == Dict("name" => "codex-agent", "kind" => "agent", "model" => "acp:codex", "reads" => "figures")
        @test K.choice_reading(c, Dict("id" => "codex"))["reading"] == "figures"
        @test K.choice_reading(c, Dict("id" => "ollama", "model" => "qwen3:14b")) == Dict("reading" => "", "says" => "")   # not an agent
        saved_models = K.OPENCODE_MODELS[]
        K.OPENCODE_MODELS[] = provider -> "zen/sees\n{\n  \"capabilities\": {\"input\": {\"image\": true}}\n}\n"
        try
            empty!(K.OPENCODE_INPUTS)
            @test only(K.model_choice(c, Dict("id" => "opencode-agent", "model" => "zen/sees"); config_dir = dir).summarizers)["reads"] == "figures"
            @test only(K.model_choice(c, Dict("id" => "opencode-agent", "model" => "zen/plain"); config_dir = dir).summarizers)["reads"] == "text"
            @test occursin("no images or PDFs", K.choice_reading(c, Dict("id" => "opencode-agent", "model" => "zen/plain"))["says"])
            @test occursin("Name a model", K.choice_reading(c, Dict("id" => "opencode-agent"))["says"])
        finally
            K.OPENCODE_MODELS[] = saved_models
            empty!(K.OPENCODE_INPUTS)
        end
        @test only(K.model_choice(c, Dict("id" => "opencode-agent", "model" => "anthropic/claude-sonnet-5"); config_dir = dir).summarizers)["model"] ==
              "acp:opencode:anthropic/claude-sonnet-5"
        @test_throws "Not a model's name" K.model_choice(c, Dict("id" => "gemini", "model" => "x; rm"); config_dir = dir)
        saved_installed = K.AGENT_INSTALLED[]
        try
            K.AGENT_INSTALLED[] = a -> a.id != "gemini"
            offered = Dict(x["id"] => x for x in call("GET", "/api/config/model")[2]["models"])
            @test offered["codex"]["place"] == "agents" && offered["codex"]["needs"] == "acp" && offered["codex"]["account"] == "your ChatGPT plan"
            machine = call("GET", "/api/config/model")[2]["machine"]["acp"]
            @test machine["codex"]["installed"] && !machine["gemini"]["installed"]
            @test occursin("Gemini is not installed here", K.acp_problem("acp:gemini")) && K.acp_problem("acp:codex") === nothing &&
                  K.acp_problem("opus") === nothing && K.acp_problem("acp:claude") === nothing
            @test occursin("not installed", K.try_model(kb, Dict("id" => "gemini"))["error"]) || !K.AGENTS_AVAILABLE[]()
            call("POST", "/api/config/model", Dict("id" => "codex", "model" => "gpt-5.5"))
            @test kb.config.summarizer == kb.config.code_summarizer == "codex-agent-gpt-5.5"
            @test K.current_choice(kb.config) == Dict("id" => "codex", "model" => "gpt-5.5", "url" => "")
            @test !K.reads_pdf(K.maybe_summarizer(kb.config, "codex-agent-gpt-5.5"))
        finally
            K.AGENT_INSTALLED[] = saved_installed
        end
        call("POST", "/api/config/model", Dict("id" => "opencode", "model" => "deepseek-v4.1-flash"))
        # The group's focus areas and the tutoring profile, from the Configuration page.
        K.save_settings!(kb, Dict("group.questions" => [Dict("id" => "stage", "text" => "Your stage?", "options" => ["Student", " ", "Staff"])]))
        @test only(kb.config.group.questions).options == ["Student", "Staff"]
        @test_throws "same id" K.save_settings!(kb, Dict("group.questions" => [Dict("id" => "a", "text" => "A?", "options" => ["x"]),
                                                                              Dict("id" => "a", "text" => "B?", "options" => ["y"])]))
        @test_throws "needs options" K.save_settings!(kb, Dict("group.questions" => [Dict("id" => "a", "text" => "A?", "options" => [])]))
        @test K.coerce_setting("watch.days", "7") === 7 && K.coerce_setting("watch.hours", "1.5") === 1.5 && K.coerce_setting("watch.days", 3) === 3
        # The front page's panels: the default four until the group names its own, kept in the order given.
        @test [p.title for p in kb.config.group.panels] == ["Papers", "Tutor", "Findings", "Projects"]
        K.save_settings!(kb, Dict("group.panels" => [Dict("title" => " Field notes ", "text" => "What we saw.", "link" => "/findings"),
                                                     Dict("title" => "Seminar", "text" => "Thursdays at four.")]))
        @test kb.config.group.panels == [K.Panel("Field notes", "What we saw.", "/findings"), K.Panel("Seminar", "Thursdays at four.", "")]
        @test K.load_config().group.panels == kb.config.group.panels                  # in the settings file too
        page = K.front_page(kb.config)
        @test occursin("- title: \"Field notes\"\n    details: \"What we saw.\"\n    link: \"/findings\"", page) &&
              occursin("- title: \"Seminar\"\n    details: \"Thursdays at four.\"\n", page) && !occursin("Tutor", page)
        @test_throws "needs a title" K.coerce_setting("group.panels", [Dict("text" => "No title")])
        K.save_settings!(kb, Dict("group.panels" => []))
        @test !occursin("features:", K.front_page(kb.config))
        @test_throws "a whole number" K.coerce_setting("watch.days", "seven")
        s, conf = call("GET", "/api/config")
        @test only(x for x in conf["settings"] if x["key"] == "group.focus_areas")["value"] == [Dict("name" => "Recovery", "description" => "How reefs recover")]
        @test only(x for x in conf["settings"] if x["key"] == "dataset.role")["value"] == "none"           # as read alone, above
        @test call("GET", "/api/config/conflicts") == (200, Dict("conflicts" => []))
        # A key someone issued, saved for the dataset it reaches.
        key = """name = "b: rowan"\nrole = "consume"\nendpoint = "https://e.example"\nbucket = "b"\nprefix = "kb"\naccess_key_id = "k"\nsecret_access_key = "s"\n"""
        t = K.save_key(key; config_dir = joinpath(dir, "keys"))
        @test t["role"] == "consume" && t["bucket"] == "b" && filemode(t["credentials"]) & 0o777 == 0o600 && !haskey(t, "stream")
        @test_throws "not a key file" K.save_key("role = \"consume\""; config_dir = joinpath(dir, "keys"))
        close(kb)
    end
end

@zset "the knowledge base's look" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    c = kb.config
    call(method, target, body = UInt8[]) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "image/png"], body), K.local_caller(kb));
                                            (r.status, r.body))
    # Zemi's own images until the content has its own.
    @test !any(b -> b["own"], values(JSON.parse(String(call("GET", "/api/config/brand")[2]))))
    @test first.(K.hero_files(c)) == ["hero-light.svg", "hero-dark.svg"] && occursin("dark: /hero-dark.svg", K.hero_image(c))
    # A logo, not square: centred on a transparent square, then made into the logo, the icon and the favicon.
    red = [K.RGBA{K.N0f8}(1, 0, 0, 1) for _ in 1:60, _ in 1:120]
    @test call("POST", "/api/config/brand/logo", K.png_bytes(red))[1] == 200
    logo = K.PNGFiles.load(K.content_path(c, "assets", "logo.png"))
    @test size(logo) == (256, 256) && K.alpha(logo[10, 128]) == 0 && logo[128, 128] == K.RGBA{K.N0f8}(1, 0, 0, 1)
    @test size(K.PNGFiles.load(K.content_path(c, "assets", "icon.png"))) == (64, 64)
    ico = read(K.content_path(c, "assets", "favicon.ico"))
    @test ico[1:6] == UInt8[0, 0, 1, 0, 3, 0] && ico[7] == 16 && ico[23] == 32 && ico[39] == 48
    @test K.site_icon(c, "favicon.ico") == K.content_path(c, "assets", "favicon.ico")
    # The page shown while the service restarts: its own headline, else the package's.
    @test count("Back in a moment", K.down_page(c)) == 2
    tidy = K.Config(; group = K.Group(; restarting = "Tidying <the> shelves"))
    @test count("Tidying &lt;the&gt; shelves", K.down_page(tidy)) == 2 && !occursin("Back in a moment", K.down_page(tidy))
    @test K.hero_files(c) == ["logo.png" => K.content_path(c, "assets", "logo.png")] && occursin("src: /logo.png", K.hero_image(c))
    @test occursin("at least 64 pixels", String(call("POST", "/api/config/brand/logo", K.png_bytes(red[1:20, 1:20]))[2]))
    @test call("POST", "/api/config/brand/logo", Vector{UInt8}("not an image"))[1] == 400
    # The front page's images: an SVG without scripts or links, or a PNG; one stands in for the other.
    svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>"
    @test call("POST", "/api/config/brand/hero-dark", Vector{UInt8}(svg))[1] == 200
    @test K.hero_files(c) == ["hero-dark.svg" => K.content_path(c, "assets", "hero-dark.svg")]
    @test call("POST", "/api/config/brand/hero-light", K.png_bytes(red))[1] == 200
    @test first.(K.hero_files(c)) == ["hero-light.png", "hero-dark.svg"]
    for bad in ("<svg><script>alert(1)</script></svg>", "<svg onload=\"x()\"></svg>", "<svg><image href=\"https://e.example/x.png\"/></svg>",
                "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:script>alert(1)</s:script></svg>", "<svg/onload=\"x()\"></svg>",
                "<!DOCTYPE svg [<!ENTITY x \"y\">]><svg></svg>")
        @test call("POST", "/api/config/brand/hero-dark", Vector{UInt8}(bad))[1] == 400
    end
    @test call("GET", "/api/config/brand/hero-dark")[2] == Vector{UInt8}(svg)
    # Zemi's put back.
    @test call("POST", "/api/config/brand/logo?reset=1")[1] == 200 && !isfile(K.content_path(c, "assets", "favicon.ico"))
    call("POST", "/api/config/brand/hero-light?reset=1"); call("POST", "/api/config/brand/hero-dark?reset=1")
    @test first.(K.hero_files(c)) == ["hero-light.svg", "hero-dark.svg"]
    close(kb)
end

@zset "request bodies" begin
    req = K.HTTP.Request("POST", "/x", [], Vector{UInt8}("""{"a": 1}"""))
    @test K.json_body(req) == Dict("a" => 1) && K.json_body(req) == Dict("a" => 1)     # read twice, it is still there
    @test K.json_body(K.HTTP.Request("POST", "/x", [], UInt8[])) == Dict{String,Any}()
    form = K.HTTP.Request("POST", "/x", [], Vector{UInt8}("url=https%3A%2F%2Fexample.org&name=Bea"))
    @test K.form_body(form) == Dict("url" => "https://example.org", "name" => "Bea") && K.body_bytes(form) == Vector{UInt8}("url=https%3A%2F%2Fexample.org&name=Bea")
end

@zset "request times" begin
    saved = copy(K.METRICS)
    empty!(K.METRICS)
    try
        route(method, target) = K.metric_route(K.HTTP.Request(method, target), filter(!isempty, split(target, '/')))
        # Each request under the pattern it matched; long polls marked; the rest under their first parts.
        @test route("GET", "/api/tasks/EHS-12") == ("GET /api/tasks/:task", false)
        @test route("GET", "/api/tasks/changes") == ("GET /api/tasks/changes", true)
        @test route("GET", "/api/presence") == ("GET /api/presence", true) && route("POST", "/api/presence") == ("POST /api/presence", false)
        @test route("GET", "/api/nowhere/at/all") == ("GET /api/nowhere", false)
        @test route("GET", "/auth/sign-in") == ("GET /auth/sign-in", false) && route("GET", "/kb/papers") == ("site", false)
        # A request's work is done on the default threads: HTTP.jl's one interactive thread only waits.
        @test K.on_workers(() -> Threads.threadpool()) == :default
        # A route's first requests compile what they run, so they are counted but not timed.
        foreach(s -> K.record!("GET /api/x", 200, s), (5.0, 4.0, 0.010, 0.020, 0.030))
        K.record!("GET /api/x", 500, 0.040)
        x = only(m for m in K.metrics_json() if m["route"] == "GET /api/x")
        @test (x["count"], x["errors"], x["mean_ms"], x["p95_ms"], x["max_ms"]) == (6, 1, 25.0, 40.0, 40.0)
        foreach(_ -> K.record!("GET /api/w", 200, 25.0; waits = true), 1:3)
        K.record!("GET /api/y", 200, 0.001)
        @test [m["route"] for m in K.metrics_json()] == ["GET /api/x", "GET /api/y", "GET /api/w"]   # long polls last
        @test only(m for m in K.metrics_json() if m["route"] == "GET /api/y")["mean_ms"] === nothing
        # The latest times are kept for the percentile, the oldest given up.
        foreach(i -> K.record!("GET /api/z", 200, i / 1000), 1:1102)
        z = K.METRICS["GET /api/z"]
        @test length(z.recent) == K.METRIC_RECENT && minimum(z.recent) == 0.103 && K.percentile(z, 0.95) == 1.052
    finally
        empty!(K.METRICS)
        merge!(K.METRICS, saved)
    end
end

@zset "routes" begin
    # A literal part wins over a named one; `*paper` takes the rest of the path, slashes and all.
    r, path = K.find_route("GET", ["api", "tasks", "search"])
    @test r.pattern == "/api/tasks/search" && isempty(path)
    r, path = K.find_route("GET", ["api", "tasks", "KB-12"])
    @test r.pattern == "/api/tasks/:task" && path[:task] == "KB-12" && r.project == K.VIEW
    r, path = K.find_route("GET", ["api", "paper", "hep-th", "9901001"])
    @test r.pattern == "/api/paper/*paper" && path[:paper] == "hep-th/9901001"
    @test K.find_route("GET", ["api", "paper"]) === nothing
    @test K.find_route("DELETE", ["api", "tasks", "KB-12"]) === nothing
    # Declaring a route again, as Revise does, replaces it.
    n = length(K.ROUTES[])
    try
        K.route!(c -> 1, "GET", "/api/zz-test/:key"; project = K.VIEW)
        K.route!(c -> 2, "GET", "/api/zz-test/:key"; project = K.VIEW)
        @test length(K.ROUTES[]) == n + 1 && K.find_route("GET", ["api", "zz-test", "A"])[1].f(nothing) == 2
    finally
        K.ROUTES[] = filter(r -> r.pattern != "/api/zz-test/:key", K.ROUTES[])
    end
    # A route needing project access names the project.
    @test_throws ErrorException K.route!(c -> 1, "GET", "/api/zz-test"; project = K.VIEW)

    kb = open_kb(temp_config())
    try
        call(method, target) = (r = K.handle(kb, K.HTTP.Request(method, target)); (r.status, K.JSON.parse(String(r.body))))
        @test call("GET", "/api/zz-nothing")[1] == 404
        @test call("DELETE", "/api/status")[1] == 405
        # A task of a project that does not exist, or a reference that is no task's, is not found.
        @test call("GET", "/api/tasks/ZZ-1") == (404, Dict("error" => "No task ZZ-1"))
        @test call("GET", "/api/tasks/nonsense")[1] == 404
    finally
        close(kb)
    end
end

@zset "uploaded PDF, site and API" begin
    # A request refused with a reason is a warning in the log; any other failure, an error.
    req = K.HTTP.Request("POST", "/api/projects")
    @test_logs (:warn, "API request refused: A project's key is already TP") K.log_failure(req, ErrorException("A project's key is already TP"), [])
    @test_logs (:error, "API request failed") K.log_failure(req, BoundsError([1], 2), [])
    # The person is told the reason for a refusal, and of anything else only that it went wrong.
    @test K.client_message(ErrorException("No project ZZ")) == "No project ZZ"
    @test K.client_message(K.Refusal(404, "No task ZZ-1")) == "No task ZZ-1"
    # The status says why: none of that name, not permitted, not as asked, or the service's own failure.
    @test K.error_status.([K.Refusal(404, ""), K.Refusal(403, ""), ErrorException(""), BoundsError([1], 2)]) == [404, 403, 400, 500]
    @test !occursin("/", K.client_message(SystemError("opening /home/svc/.config/x", 2)))
    dir = mktempdir()
    pdf = joinpath(dir, "upload.pdf")
    write(joinpath(dir, "page.txt"), """
        %%MediaBox 0 0 612 792
        %%Font F1 Helvetica
        BT /F1 24 Tf 72 700 Td (A Test Paper Title) Tj ET
        BT /F1 10 Tf 72 650 Td (Abstract. We check that uploaded papers join the knowledge base.) Tj ET
        BT /F1 10 Tf 72 620 Td (Coral polyps are fed by algae living in their tissue.) Tj ET
        BT /F1 10 Tf 72 606 Td (The reef crest breaks the force of storm waves.) Tj ET
        """)
    run(`$MUTOOL create -o $pdf $(joinpath(dir, "page.txt"))`)
    # A stand-in summarizer, so reading the upload summarizes and classifies it the same everywhere.
    port = 18000 + rand(0:999)
    stand_in = K.HTTP.serve!("127.0.0.1", port) do req
        content = K.JSON.parse(String(req.body))["messages"][end]["content"]
        prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
        reply = occursin("\"document_type\"", prompt) ? """{"document_type": "journal article", "relevance": 1, "one_line": "It checks."}""" :
                occursin("Section summaries:", prompt) ? "Paper summary.\nTopics: checks" : "Summary of a section."
        K.HTTP.Response(200, K.JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))],
                                              "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 5))))
    end
    kb = open_kb(temp_config(layers = Layer[], summarizers = [Summarizer(; name = "stand-in", url = "http://127.0.0.1:$port", model = "m")],
                             summarizer = "stand-in", code_summarizer = "stand-in", judge = "stand-in"))
    K._KB[] = kb
    try
        id = add_pdf!(kb, pdf; added_by = "Ada")
        @test startswith(id, "doc-") && add_pdf!(kb, pdf) == id    # the same file is the same paper
        p = K.paper_row(kb, id)
        @test p.title == "A Test Paper Title" && startswith(p.abstract, "We check")
        K.take_changes!()
        rm(K.changes_stamp(kb.config); force = true)
        r = only(ingest!(kb, [id]))
        @test r.ok && r.parsed
        # Read outside a job too, it is written into the site served.
        @test isfile(K.changes_stamp(kb.config)) && id in K.take_changes!()
        @test only(mentions(kb, id)).author == "Ada"
        # Described with a date but without arXiv's other metadata, and without an arXiv link.
        K.execute!(kb, """UPDATE papers SET published = '2026-09-01', updated = NULL, primary_category = NULL,
                          categories = NULL, version = NULL WHERE doc_id = ?""", (id,))
        text = K.format_paper(kb, id)
        @test occursin("Published 2026-09-01\n", text) && !occursin("arxiv.org", text)
        @test_throws ErrorException add_pdf!(kb, joinpath(dir, "page.txt"))
        @test_throws K.Refusal add_papers!(kb, ["doc-0000000000"])

        # Every paper's arrival is recorded, once: how it came, and who added it where known.
        add_papers!(kb, ["2609.00001"]; source = "watch", by = "Bea")
        add_papers!(kb, ["2609.00001"])
        @test [(m.source, m.author) for m in mentions(kb, "2609.00001")] == [("watch", "Bea")]
        @test occursin("https://arxiv.org/abs/2609.00001", K.format_paper(kb, "2609.00001"))
        @test_throws ErrorException add_papers!(kb, ["2609.00002"]; source = "elsewhere")

        # The site: a page per paper, index pages and the search data.
        K.execute!(kb, "UPDATE papers SET title = 'An arXiv paper', abstract = ?, metadata_at = 'x', primary_category = 'physics.ao-ph' WHERE doc_id = '2609.00001'",
                   ("Uses \$\\beta\$ and *stars*.",))
        site, public = joinpath(dir, "site"), joinpath(dir, "public")
        nav = write_site(kb, site, public; related = false)
        @test nav.papers == 2 && nav.topics == ["Atmospheric and oceanic physics" => "topics/physics-ao-ph.md"]
        upload_page = K.JSON.parsefile(joinpath(public, "kb-data", "papers", K.page_slug(id) * ".json"))
        @test upload_page["local"] && [(p["where"], p["author"]) for p in upload_page["posts"]] == [("Uploaded", "Ada")]
        # The lists of papers are drawn from papers.json: how each came, and each topic's page from its data file.
        @test occursin("<KBPaperList by=\"month\" />", read(joinpath(site, nav.timeline), String))
        listed = Dict(r["id"] => r for r in K.JSON.parsefile(joinpath(public, "papers.json")))
        @test startswith(only(listed[id]["arrivals"])["text"], "uploaded by Ada") &&
              startswith(only(listed["2609.00001"]["arrivals"])["text"], "added from the arXiv watch by Bea")
        @test listed["2609.00001"]["category_title"] == "Atmospheric and oceanic physics"
        @test K.JSON.parsefile(joinpath(public, "kb-data", "topics", "physics-ao-ph.json"))["title"] == "Atmospheric and oceanic physics"
        @test read(joinpath(site, "topics", "physics-ao-ph.md"), String) == K.template_markdown("topics")
        arxiv_page = K.JSON.parsefile(joinpath(public, "kb-data", "papers", "2609-00001.json"))
        @test arxiv_page["abstract"] == "Uses \$\\beta\$ and *stars*." && !arxiv_page["local"]   # as stored, for the page to render
        @test occursin("<KBSearch", read(joinpath(site, "index.md"), String))
        @test occursin("<KBStatusTables />", read(joinpath(site, nav.status), String))
        contents = K.JSON.parsefile(joinpath(public, "status.json"))
        @test contents["papers"]["recorded"] == 2 && contents["papers"]["uploaded"] == 1
        @test Dict("who" => "Ada", "papers" => 1) in contents["shared_by"]
        records = K.JSON.parsefile(joinpath(public, "papers.json"))
        @test Set(r["id"] for r in records) == Set([id, "2609.00001"])
        mtime0 = mtime(joinpath(site, "index.md"))
        write_site(kb, site, public; related = false)
        @test mtime(joinpath(site, "index.md")) == mtime0            # unchanged pages are not rewritten
        # A paper's page is a stub for the build, its content a data file; the template is built once.
        @test read(joinpath(site, "papers", "2609-00001.md"), String) == K.template_markdown("papers") ==
              read(joinpath(site, "templates", "paper.md"), String)
        @test K.JSON.parsefile(joinpath(public, "kb-data", "papers", "2609-00001.json"))["title"] == "An arXiv paper"

        # In the built site, a copy of the built template for each data file, and none left for one gone.
        built = mktempdir()
        tpl(path...) = joinpath(built, "kb", path...)
        write(mkpath(tpl("templates")) * "/paper.html", "<p>template</p>")
        assets(f) = joinpath(mkpath(joinpath(built, "assets")), f)
        write(assets("kb_templates_paper.md.H1.js"), "script"); write(assets("kb_templates_paper.md.H1.lean.js"), "lean")
        write(assets("kb_templates_paper.md.H1.lean.js"), "lean {\"relativePath\":\"kb/templates/paper.md\"}")
        foreach(s -> write(joinpath(mkpath(joinpath(built, "kb-data", "papers")), s * ".json"), "{}"), ("a-1", "b-2"))
        write(joinpath(mkpath(tpl("papers", "a-1")), "nb.html"), "a notebook's page")
        @test K.stamp_templates!(built) == 2 && read(tpl("papers", "b-2.html"), String) == "<p>template</p>"
        # Each copy's script names its own page, whose address VitePress then keeps.
        @test read(assets("kb_papers_b-2.md.H1.$(K.TEMPLATE_COPY).js"), String) == "script" &&
              read(assets("kb_papers_b-2.md.H1.$(K.TEMPLATE_COPY).lean.js"), String) == "lean {\"relativePath\":\"kb/papers/b-2.md\"}"
        @test K.stamp_templates!(built) == 0
        rm(joinpath(built, "kb-data", "papers", "b-2.json"))
        write(tpl("papers", "built.html"), "a page built for itself")
        K.stamp_templates!(built)
        @test !isfile(tpl("papers", "b-2.html")) && isfile(tpl("papers", "a-1.html")) && isfile(tpl("papers", "built.html"))
        @test !isfile(assets("kb_papers_b-2.md.H1.$(K.TEMPLATE_COPY).js")) && isfile(assets("kb_papers_a-1.md.H1.$(K.TEMPLATE_COPY).js"))
        @test isfile(tpl("papers", "a-1", "nb.html"))

        # The site served takes the knowledge base's changes without a build: data files and pages.
        @test K.refresh_site!(kb.config) === nothing                       # none served yet
        K.build_site!(kb.config; build = (out, log) -> begin
            write(mkpath(joinpath(out, "1")) * "/index.html", "home")
            write(mkpath(joinpath(out, "1", "kb", "templates")) * "/paper.html", "<p>template</p>")
        end)
        served = K.current_site(kb.config)
        @test K.refresh_site!(kb.config) >= 0 && read(joinpath(served, "kb", "papers", "2609-00001.html"), String) == "<p>template</p>"
        @test K.JSON.parsefile(joinpath(served, "kb-data", "papers", "2609-00001.json"))["title"] == "An arXiv paper"
        @test K.site_file(kb.config, "/kb/papers/not-copied-yet.html") == joinpath(served, "kb", "templates", "paper.html")
        # A paper changed changes no page the build compiles, so the refresh asks for no build.
        built = read(joinpath(served, K.BUILT_PAGES_FILE), String)
        K.execute!(kb, "UPDATE papers SET title = 'Retitled' WHERE doc_id = '2609.00001'")
        K.refresh_site!(kb.config)
        @test K.JSON.parsefile(joinpath(served, "kb-data", "papers", "2609-00001.json"))["title"] == "Retitled"
        @test read(joinpath(served, K.BUILT_PAGES_FILE), String) == built && !K.SITE.building
        K.execute!(kb, "UPDATE papers SET title = 'An arXiv paper' WHERE doc_id = '2609.00001'")

        # The API, keyword search only here since no layer is embedded.
        get(target) = (r = K.respond_local(kb, K.HTTP.Request("GET", target)); (r.status, K.JSON.parse(String(r.body))))
        status, body = get("/api/status")
        @test status == 200 && body["papers"] == 2 && body["processed"] == 1
        status, body = get("/api/search?q=reef+crest")
        @test status == 200 && body["hits"][1]["id"] == id && body["findings"] == []
        # Findings are a kind of their own: asked for alone, no documents are searched; with other kinds, none.
        @test K.search_kinds("") == (; kinds = nothing, documents = true, findings = true)
        @test K.search_kinds("paper, code") == (; kinds = ["paper", "code"], documents = true, findings = false)
        @test K.search_kinds("finding") == (; kinds = String[], documents = false, findings = true)
        @test get("/api/search?q=reef+crest&kinds=finding")[2]["hits"] == []
        top = body["hits"][1]
        @test only(top["evidence"])["ranking"] == "keyword" && only(top["evidence"])["rank"] == 1
        @test top["score"] ≈ top["max_score"]                  # first in the only ranking there is
        @test startswith(top["passages"][1]["evidence"][1]["matched"], "passage ")
        @test get("/api/search")[1] == 400
        @test get("/api/status")[2]["keyword"]["default"] == true
        # A site build running, and for how long, for the top bar.
        @test get("/api/status")[2]["building"] === nothing
        lock(() -> (K.SITE.building = true; K.SITE.started = K.Dates.now() - K.Dates.Second(90)), K.SITE_LOCK)
        @test get("/api/status")[2]["building"] in 89:92
        lock(() -> (K.SITE.building = false; K.SITE.started = nothing), K.SITE_LOCK)
        @test isempty(get("/api/search?q=reef+crest&keyword=0&layers=none")[2]["hits"])          # nothing left to search with
        @test get("/api/paper/$id")[2]["title"] == "A Test Paper Title"
        # The published record, once found, replaces what was read from the PDF, and its own abstract
        # stays; a title someone typed is kept. A paper is looked for once unless asked again.
        rec = (; title = "A Test Paper, as Published", authors = ["A. Author"], year = "2020",
               journal_ref = "J. Tests 1, 2 (2020)", doi = "10.1234/t", abstract = "Published abstract.")
        heal(; force = true) = K.heal_upload!(kb, id; force, lookup = (p; contact = "") -> rec)
        @test !heal(force = false)                                       # looked for when it was added
        @test heal() && K.paper_row(kb, id).title == rec.title && K.paper_row(kb, id).doi == "10.1234/t"
        @test K.paper_row(kb, id).journal_ref == rec.journal_ref && startswith(K.paper_row(kb, id).abstract, "We check")
        K.execute!(kb, "UPDATE papers SET title = 'My name for it' WHERE doc_id = ?", (id,))
        @test heal() && K.paper_row(kb, id).title == "My name for it"
        # A journal's name taken for the title is replaced, as no one's typed title; such uploads are looked up again.
        K.execute!(kb, "UPDATE papers SET title = 'J. Tests', looked_up_at = '2026-01-01' WHERE doc_id = ?", (id,))
        @test K.heal_upload!(kb, id; force = true, lookup = (p; contact = "") -> merge(rec, (; journal = "J. Tests"))) &&
              K.paper_row(kb, id).title == rec.title
        K.execute!(kb, "UPDATE papers SET title = 'A Test Paper Title' WHERE doc_id = ?", (id,))
        @test get("/api/paper/2609.99999")[1] == 404
        @test get("/api/nothing")[1] == 404
        @test get("/api/missing") == (200, [])          # nothing cited and lacking here
        # The upload was classified as it was read; without that, sync lists it to classify.
        @test classification(kb, id) !== nothing
        K.execute!(kb, "DELETE FROM classifications")
        plan = get("/api/sync")[2]                  # the upload is read but not classified; the arXiv paper is unread
        @test plan["unread"] == 1 && plan["job"] === nothing
        @test only(plan["tasks"])["action"] == "classify" && only(plan["tasks"])["page"] == "papers/$id"
        # Syncing, adding and the sources are on the Documents page; the Status page shows what the knowledge base holds.
        docs_page, status_page = read(joinpath(site, nav.manage), String), read(joinpath(site, nav.status), String)
        @test all(c -> occursin(c, docs_page), ("<KBSync", "<KBUpload", "<KBManager", "<KBSources"))
        @test occursin("<KBServices", status_page) && !occursin("<KBSync", status_page)

        # Managing documents: listing, and changes only from this machine's pages with the header.
        listing = get("/api/documents?q=test+paper")[2]
        @test listing["total"] == 1 && listing["documents"][1]["id"] == id && listing["documents"][1]["parsed"]
        @test get("/api/documents?state=recorded")[2]["documents"][1]["id"] == "2609.00001"
        @test get("/api/documents?state=uploaded")[2]["total"] == 1
        post(target, body; headers = ["X-Zemi" => "1", "Content-Type" => "application/json"]) =
            (r = K.respond_local(kb, K.HTTP.Request("POST", target, headers, body)); (r.status, K.JSON.parse(String(r.body))))
        remove = K.JSON.json(Dict("action" => "drop", "ids" => ["2609.00001"]))
        @test post("/api/actions", remove; headers = ["Content-Type" => "application/json"])[1] == 403
        @test post("/api/actions", remove; headers = ["X-Zemi" => "1", "Origin" => "https://example.com"])[1] == 403
        @test post("/api/actions", K.JSON.json(Dict("action" => "explode", "ids" => [id])))[1] == 400
        function finished(job)
            for _ in 1:600
                j = K.get_job(job)
                j.status == :running || return j
                sleep(0.05)
            end
            error("job $job did not finish")
        end
        status, body = post("/api/actions", remove)
        @test status == 200 && finished(body["job"]).status == :done
        @test ismissing(K.paper_id(kb, "2609.00001"))
        status, body = post("/api/documents", read(pdf); headers = ["X-Zemi" => "1", "Content-Type" => "application/pdf"])
        @test status == 200 && body["ids"] == [id] && finished(body["job"]).status == :done
        job = get("/api/jobs/$(body["job"])")[2]
        @test job["result"] isa String && job["ids"] == [id]

        # A refresh of the documents changed writes what a whole one would.
        part, whole = (mktempdir(), mktempdir()), (mktempdir(), mktempdir())
        write_site(kb, part...)
        add_papers!(kb, ["2609.00004"]; by = "Bea")
        K.execute!(kb, "UPDATE papers SET title = 'A fourth', metadata_at = 'x', primary_category = 'physics.comp-ph' WHERE doc_id = '2609.00004'")
        K.execute!(kb, "UPDATE papers SET title = 'Renamed' WHERE doc_id = ?", (id,))
        @test K.write_site_changes!(kb, part..., ["2609.00004", id]) == 2
        write_site(kb, whole...)
        json(root, path...) = K.JSON.parsefile(joinpath(root, path...))
        for f in ("2609-00004.json", K.page_slug(id) * ".json")
            @test json(part[2], "kb-data", "papers", f) == json(whole[2], "kb-data", "papers", f)
        end
        @test json(part[2], "papers.json") == json(whole[2], "papers.json")
        @test Set(readdir(joinpath(part[2], "kb-data", "topics"))) == Set(readdir(joinpath(whole[2], "kb-data", "topics"))) ∋ "physics-comp-ph.json"
        @test delete!(json(part[2], "status.json"), "at") == delete!(json(whole[2], "status.json"), "at")
        @test read(joinpath(part[2], K.BUILT_PAGES_FILE), String) == read(joinpath(whole[2], K.BUILT_PAGES_FILE), String)
        # A paper removed takes its files and its topic with it; a codebase changed needs the whole site.
        K.remove_paper!(kb, "2609.00004")
        K.write_site_changes!(kb, part..., ["2609.00004"])
        @test !isfile(joinpath(part[2], "kb-data", "papers", "2609-00004.json")) && !isfile(joinpath(part[2], "kb-data", "topics", "physics-comp-ph.json"))
        @test !any(r -> r["id"] == "2609.00004", json(part[2], "papers.json"))
        @test K.write_site_changes!(kb, part..., ["code-demo"]) === nothing
        # Jobs note what they changed; a change naming nothing is a change to everything.
        K.take_changes!()
        K.note_changes!(["a"]); K.note_changes!(["b"])
        @test K.take_changes!() == Set(["a", "b"])
        K.note_changes!(["a"]); K.note_changes!(String[]); K.note_changes!(["b"])
        @test K.take_changes!() === nothing
    finally
        K.shutdown()
        close(stand_in)
    end
end

@zset "notebooks rendered before the pages moved" begin
    # A rendering links the papers' pages where they were when it was made; a build brings it up to /kb.
    dir = mktempdir()
    old = joinpath(dir, "tides", "slate-bundle.json")
    mkpath(dirname(old))
    write(old, "[Ada 2020](slate-docpage:generated/kb/papers/2005-07226.md); [x](slate-docpage:kb/papers/2401-00001.md)")
    write(joinpath(dir, "now.json"), "slate-docpage:generated/kb/papers/a.md")            # not a bundle: left alone
    @test K.upgrade_renders!(dir) == 1 && K.upgrade_renders!(dir) == 0
    @test read(old, String) == "[Ada 2020](slate-docpage:kb/papers/2005-07226.md); [x](slate-docpage:kb/papers/2401-00001.md)"
    @test occursin("generated/kb", read(joinpath(dir, "now.json"), String))
end

@zset "site components" begin
    # The modules the site's components share, run by Node with the docs' packages (test/frontend/), and
    # the components' types, checked by vue-tsc (`npm run check` in docs/).
    root = dirname(@__DIR__)
    node = Sys.which("node")
    if node === nothing || !isdir(joinpath(root, "docs", "node_modules", "markdown-it"))
        @info "Skipping the site's component tests: they need Node and the docs' packages (npm install in docs/)"
    else
        out = IOBuffer()
        tests = ["test/frontend/" * f for f in readdir(joinpath(root, "test", "frontend")) if endswith(f, ".test.mjs")]
        ok = success(pipeline(Cmd(`$node --import ./test/frontend/register.mjs --test $tests`; dir = root);
                              stdout = out, stderr = out))
        ok || print(String(take!(out)))
        @test ok
        tsc = joinpath(root, "docs", "node_modules", "vue-tsc", "bin", "vue-tsc.js")
        if isfile(tsc)
            out = IOBuffer()
            ok = success(pipeline(Cmd(`$node $tsc --noEmit -p tsconfig.json`; dir = joinpath(root, "docs")); stdout = out, stderr = out))
            ok || print(String(take!(out)))
            @test ok
        else
            @info "Skipping the components' type check: it needs vue-tsc (npm install in docs/)"
        end
    end
end

@zset "figures in both themes" begin
    RGB, Oklab = K.RGB, K.Oklab
    lab(c) = convert(Oklab, c)
    # A figure drawn on white: black text, a red line, and a colormap with a black label on it.
    W, B, R = RGB(1.0, 1.0, 1.0), RGB(0.0, 0.0, 0.0), RGB(0.85, 0.1, 0.1)
    img = fill(W, 120, 160)
    img[10:14, 10:60] .= B                                   # text
    img[30:31, 10:150] .= R                                  # a red line
    for i in 50:110, j in 80:150                             # a colormap, with a label on it
        img[i, j] = RGB((j - 80) / 70, 0.3, 1 - (j - 80) / 70)
    end
    img[70:74, 90:100] .= B
    dir = mktempdir()
    src = joinpath(dir, "fig.png")
    K.PNGFiles.save(src, img)
    t = K.theme_figures(src)
    @test t == (; light = src, dark = joinpath(dir, "fig-dark.png")) && isfile(t.dark)
    dark = K.PNGFiles.load(t.dark)
    near(c, d) = abs(lab(c).l - d.l) < 0.03
    @test near(dark[1, 1], K.THEME_COLORS.dark.bg)            # white: the dark theme's background
    @test near(dark[12, 30], K.THEME_COLORS.dark.fg)          # black text: its text
    @test abs(K.chroma(lab(dark[30, 80])) - K.chroma(lab(R))) < 0.03 && lab(dark[30, 80]).l >= K.DARK_MIN_L - 0.01
    same(a, b) = all(abs(Float64(f(a)) - Float64(f(b))) <= 2 / 255 for f in (K.Colors.red, K.Colors.green, K.Colors.blue))
    @test same(dark[90, 120], img[90, 120]) && same(dark[60, 145], img[60, 145])   # the colormap as it was
    @test lab(dark[72, 95]).l < 0.2                           # and the label on it, still black
    # Kept, and made again when the figure changes.
    made = mtime(t.dark)
    sleep(1.1); K.theme_figures(src)
    @test mtime(t.dark) == made
    sleep(1.1); K.PNGFiles.save(src, img); K.theme_figures(src)
    @test mtime(t.dark) > made

    # A figure drawn on dark gets a copy for the light theme; one drawn on neither (a photograph) none.
    dsrc = joinpath(dir, "dark.png")
    K.PNGFiles.save(dsrc, dark)
    d = K.theme_figures(dsrc)
    @test d == (; light = joinpath(dir, "dark-light.png"), dark = dsrc)
    light = K.PNGFiles.load(d.light)
    @test lab(light[1, 1]).l > 0.97 && lab(light[12, 30]).l < 0.45
    photo = joinpath(dir, "photo.png")
    K.PNGFiles.save(photo, [RGB(rand(), rand(), rand()) for _ in 1:60, _ in 1:60])
    @test K.theme_figures(photo) === nothing && !isfile(joinpath(dir, "photo-dark.png"))
    @test K.image_size(src) == (160, 120)
    # A WebP figure's copy for the other theme is WebP too.
    wsrc = joinpath(dir, "fig-w.webp")
    K.save_image(wsrc, img)
    tw = K.theme_figures(wsrc)
    @test tw == (; light = wsrc, dark = joinpath(dir, "fig-w-dark.webp")) && K.image_size(tw.dark) == (160, 120)
    @test near(K.load_image(tw.dark)[1, 1], K.THEME_COLORS.dark.bg) && near(K.load_image(tw.dark)[12, 30], K.THEME_COLORS.dark.fg)
end

@zset "the build served" begin
    c = temp_config()
    @test K.current_site(c) === nothing
    old, new = (joinpath(K.builds_dir(c), id, "1") for id in ("20261001T000000", "20261002T000000"))
    mkpath(old); mkpath(new)
    # Named in a file, relative to the site's folder, which a switch replaces in one step.
    K.switch_site!(c, old)
    @test K.current_site(c) == old && read(K.current_file(c), String) == "builds/20261001T000000/1"
    K.switch_site!(c, new)
    @test K.current_site(c) == new && !ispath(K.current_file(c) * ".new")
    # A link to it, as earlier versions made, is read, and the next switch replaces it with the file.
    rm(K.current_file(c))
    symlink(old, K.current_file(c))
    @test K.current_site(c) == old
    K.switch_site!(c, new)
    @test !islink(K.current_file(c)) && K.current_site(c) == new
end

@zset "the site's environment starts from the manifest the docs come with" begin
    docs, env = mktempdir(), mktempdir()
    versioned = "Manifest-v$(VERSION.major).$(VERSION.minor).toml"
    # Without one, the environment is left as it is, to be resolved.
    write(joinpath(env, "Manifest.toml"), "old")
    @test !K.seed_docs_manifest!(env; docs) && read(joinpath(env, "Manifest.toml"), String) == "old"
    # With one, it is the environment's only manifest, whichever name it has.
    write(joinpath(docs, "Manifest.toml"), "shipped")
    write(joinpath(env, versioned), "stale")
    @test K.seed_docs_manifest!(env; docs)
    @test read(joinpath(env, "Manifest.toml"), String) == "shipped" && !isfile(joinpath(env, versioned))
    write(joinpath(docs, versioned), "shipped for this Julia")
    @test K.seed_docs_manifest!(env; docs)
    @test read(joinpath(env, versioned), String) == "shipped for this Julia" && !isfile(joinpath(env, "Manifest.toml"))
end

@zset "old site builds are removed" begin
    # The builds that built (each with its record) are kept, the newest two and the one served; one that
    # failed goes, its leftover sources too, and one newer than them all, running still, stays.
    c = temp_config()
    b = K.builds_dir(c)
    ids = ["20261001T000000", "20261002T000000", "20261003T000000", "20261004T000000", "20261005T000000", "20261006T000000"]
    foreach(id -> (mkpath(joinpath(b, id, "1")); write(joinpath(b, id * ".log"), "")), ids)
    foreach(i -> write(joinpath(b, ids[i] * ".json"), "{}"), (1, 2, 4, 5))
    mkpath(joinpath(b, "node_modules")); mkpath(joinpath(b, ids[3] * ".docs")); mkpath(joinpath(b, ids[6] * ".docs"))
    K.switch_site!(c, joinpath(b, ids[1], "1"))                           # an old build is the one served
    K.prune_builds!(c)
    @test sort(filter(d -> !endswith(d, ".log") && !endswith(d, ".json"), readdir(b))) ==
          [ids[1], ids[4], ids[5], ids[6], ids[6] * ".docs", "node_modules"]
    @test !isfile(joinpath(b, ids[2] * ".log")) && !isfile(joinpath(b, ids[3] * ".log")) && isfile(joinpath(b, ids[6] * ".log"))
end

@zset "site builds a run leaves behind" begin
    c = temp_config()
    mkpath(K.builds_dir(c))
    file = K.build_pid_file(K.builds_dir(c))
    # A build records its process while it runs, and its output is logged.
    io = IOBuffer()
    @test K.run_logged(`sh -c "sleep 0.5; cat $file; echo; echo built"`, io; pid_file = file)
    log = String(take!(io))
    @test occursin("built", log) && tryparse(Int, strip(split(log, '\n')[1])) !== nothing && !isfile(file)
    # One left running by an earlier run is stopped, with what it started; a process that has since
    # taken its number is not.
    child = tempname()
    stale = run(Cmd(`bash -c "sleep 60 & echo \$! > $child; exec -a 'julia docs/make.jl' sleep 60"`; detach = true); wait = false)
    timedwait(() -> isfile(child) && !isempty(read(child, String)), 5)
    write(file, string(getpid(stale)))
    K.reap_stale_build!(c)
    alive(pid) = success(pipeline(`kill -0 $pid`; stderr = devnull))
    @test timedwait(() -> process_exited(stale), 15) == :ok && !alive(parse(Int, strip(read(child, String)))) && !isfile(file)
    other = run(`sleep 60`; wait = false)
    write(file, string(getpid(other)))
    K.reap_stale_build!(c)
    @test !process_exited(other) && !isfile(file)
    kill(other)
end
