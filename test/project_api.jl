# The API behind the Projects page: a person's changes, and the board read back.
# Each testset is a statement of the file (see runtests.jl).

@zset "the Projects page's API: projects, tasks and notes made, and what waits on the person" begin
    kb, R, me, bot = for_rowan()
    api(args...) = api_call(kb, args...)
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
    s, b = api("POST", "/api/projects/WEB", Dict("description" => "The board's web page."))
    @test s == 200 && b["project"]["description"] == "The board's web page."
    @test api("GET", "/api/projects/WEB")[2]["milestones"] == []   # an empty list, before there are any
    @test api("GET", "/api/projects/FNREF1")[1] == 404                       # a key no project has
    close(kb)
end

@zset "the Projects page's API: declining, sending back, searching, linking and deleting" begin
    kb, R, me, bot = for_rowan()
    api(args...) = api_call(kb, args...)
    api("POST", "/api/projects", Dict("name" => "Web", "key" => "web"))
    api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Draw the board"))
    api("POST", "/api/tasks/WEB-1", Dict("status" => "in_progress"))
    # Declining a proposal: listed among the declined with why, and brought back.
    prop = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Maybe later", "status" => "proposed"))[2]["ref"]
    @test api("POST", "/api/tasks/$prop/decline", Dict("reason" => "Not this term"))[1] == 200
    s, d = api("GET", "/api/projects/WEB/declined")
    @test s == 200 && [(x["ref"], x["reason"]) for x in d] == [(prop, "Not this term")]
    @test api("POST", "/api/tasks/$prop/decline", Dict("undo" => true))[2]["status"] == "proposed"
    api("POST", "/api/tasks/$prop/delete", Dict())
    # Sending a reviewed task back.
    rv = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Reviewed", "status" => "review"))[2]["ref"]
    s, t = api("POST", "/api/tasks/$rv/send-back", Dict("request" => "Add the legend.", "subtasks" => ["Legend"]))
    @test s == 200 && t["status"] == "in_progress" && t["sent_back"] && t["subtasks_list"][1]["title"] == "Legend"
    @test api("POST", "/api/tasks/$rv/send-back", Dict("request" => "Again"))[1] == 400            # not in review now
    api("POST", "/api/tasks/$rv/delete", Dict())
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
    close(kb)
end
