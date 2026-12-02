# Milestones: changed after they are made, the active one new tasks go into, finished (archiving their
# work, settling what is unfinished), and the project's history and review they make.
# Each testset is a statement of the file (see runtests.jl).

@zset "a milestone is changed after it is made: its dates, description and name" begin
    # What is not given stays.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Milestones"; key = "ME", by = me)
    @test_throws ErrorException K.create_milestone!(kb, "ME", "Bad date"; due = "soon")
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
    close(kb)
end

@zset "new tasks go into the project's active milestone, subtasks into their parent's" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    K.create_milestone!(kb, "NE", "Now"); K.create_milestone!(kb, "NE", "Later")
    K.set_active_milestone!(kb, "NE", "Now")
    @test only(p for p in K.projects(kb) if p.key == "NE").active_milestone == "Now" && any(m -> m.name == "Now" && m.active, K.milestones(kb, "NE"))
    plain = K.create_task!(kb, "NE", "Goes into Now"; by = me)
    given = K.create_task!(kb, "NE", "Goes into Later"; milestone = "Later", subtasks = ["Follows its parent"], by = me)
    @test K.task(kb, plain).milestone == "Now" && K.task(kb, given).milestone == "Later"
    @test K.task(kb, K.task(kb, given).subtasks_list[1].ref).milestone == "Later"
    K.set_active_milestone!(kb, "NE", "")
    @test K.task(kb, K.create_task!(kb, "NE", "No milestone"; by = me)).milestone == ""
    close(kb)
end

@zset "marking a milestone done archives its completed tasks; an unfinished one stays until completed" begin
    # It is no longer the active milestone, and a milestone's date passing changes nothing.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    K.create_milestone!(kb, "NE", "Later")
    K.set_active_milestone!(kb, "NE", "Later")
    given = K.create_task!(kb, "NE", "Done in Later"; subtasks = ["Its step"], by = me)
    K.update_task!(kb, given; status = "done", with_subtasks = true, by = me)
    unfinished = K.create_task!(kb, "NE", "Unfinished in Later"; milestone = "Later", by = me)
    K.finish_milestone!(kb, "NE", "Later"; by = me)
    @test !isempty(K.task(kb, given).archived_at) && !isempty(K.task(kb, K.task(kb, given).subtasks_list[1].ref).archived_at)
    @test isempty(K.task(kb, unfinished).archived_at) && only(p for p in K.projects(kb) if p.key == "NE").active_milestone == ""
    @test only(m for m in K.milestones(kb, "NE") if m.name == "Later").closed
    @test K.task(kb, given).activity[end].who == "Milestone Later"
    K.update_task!(kb, unfinished; status = "done", by = me)
    @test !isempty(K.task(kb, unfinished).archived_at)
    K.create_milestone!(kb, "NE", "Past"; due = "2000-01-01")
    past = K.create_task!(kb, "NE", "Done in a past milestone"; milestone = "Past", by = me)
    K.update_task!(kb, past; status = "done", by = me)
    @test isempty(K.task(kb, past).archived_at)
    K.finish_milestone!(kb, "NE", "Later"; reopen = true, by = me)
    @test !only(m for m in K.milestones(kb, "NE") if m.name == "Later").closed
    close(kb)
end

@zset "completing a milestone settles its unfinished tasks as decided, and makes the project's history" begin
    # Done with what is under them (then archived with the rest), or to the backlog, into another
    # milestone; only the project's own tasks. The history lists milestones done, newest first, with
    # the work finished in them, and other archived work by day; a milestone reopened leaves it.
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    K.create_milestone!(kb, "NE", "Sprint"); K.create_milestone!(kb, "NE", "Next sprint")
    finish_me = K.create_task!(kb, "NE", "Finish me"; milestone = "Sprint", status = "in_progress", subtasks = ["Its part"], by = me)
    carry_me = K.create_task!(kb, "NE", "Carry me over"; milestone = "Sprint", status = "ready", by = me)
    @test_throws "either marked done or moved" K.finish_milestone!(kb, "NE", "Sprint";
        decisions = [(; ref = carry_me, action = "drop", milestone = "")], by = me)
    K.create_project!(kb, "Neighbour"; key = "NB", by = me)
    theirs = K.create_task!(kb, "NB", "Theirs"; status = "ready", by = me)
    for ref in (theirs, "NB-999")                                    # refused as one that is not there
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
    h = K.project_history(kb, "NE")
    sprint = only(m for m in h.milestones if m.name == "Sprint")
    @test !isempty(sprint.closed_at) && [t.ref for t in sprint.tasks] == [finish_me]
    @test only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed_at == sprint.closed_at
    @test all(a -> all(t -> !isempty(t.archived_at) && startswith(t.archived_at, a.day), a.tasks), h.archived)
    K.finish_milestone!(kb, "NE", "Sprint"; reopen = true, by = me)
    @test !any(m -> m.name == "Sprint", K.project_history(kb, "NE").milestones)
    @test isempty(only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed_at)
    close(kb)
end

@zset "a project's review: totals, the columns over time in readable steps, and the milestones' spans" begin
    kb, R, me, bot = for_rowan()
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    K.create_milestone!(kb, "NE", "Sprint")
    K.create_task!(kb, "NE", "Finished in it"; milestone = "Sprint", status = "done", by = me)
    K.create_task!(kb, "NE", "Still open"; status = "ready", by = me)
    K.create_task!(kb, "NE", "Being looked at"; status = "review", by = me)
    K.finish_milestone!(kb, "NE", "Sprint"; by = me)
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
    later = K.project_review(kb, "NE"; now = K.Dates.now(K.Dates.UTC) + K.Dates.Day(10))
    @test later["step"] == "day" && length(later["buckets"]) in 11:12
    close(kb)
end
