# Working now (ZEMI-358): who is working on which Slate notebook, for the people of its project to see and
# join. The rooms already know who is in which notebook (collab.jl); a notebook's pages add what it is
# (its title, an outline of its sections, the latest figure) and how it may be seen and joined.
#
# Being seen is each person's choice (`slate_show`: off, visible, with details), and so is being joined
# (`slate_drop_in`: no, ask me, open). A notebook may set either for itself, for everyone in it. Without
# that, the most private choice of the people in it holds, so no one's choice shows another's work. A
# person who chose not to be seen is counted, never named. The outline is shown, never the code.

migration!(35, [
    "ALTER TABLE users ADD COLUMN slate_show TEXT NOT NULL DEFAULT 'off'",
    "ALTER TABLE users ADD COLUMN slate_drop_in TEXT NOT NULL DEFAULT 'no'",
    """CREATE TABLE room_notebooks (
        room TEXT PRIMARY KEY,
        project TEXT NOT NULL,
        document TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        outline TEXT NOT NULL DEFAULT '[]',
        show TEXT NOT NULL DEFAULT '',
        drop_in TEXT NOT NULL DEFAULT '',
        hub TEXT NOT NULL DEFAULT '',
        address TEXT NOT NULL DEFAULT '',
        shot BLOB,
        shot_type TEXT,
        shot_at TEXT,
        changed_at TEXT NOT NULL)""",
    """CREATE TABLE room_contributors (
        room TEXT NOT NULL,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        first_at TEXT NOT NULL,
        last_at TEXT NOT NULL,
        PRIMARY KEY (room, user_id))"""])

# A notebook may be shared with chosen people of its project rather than all who contribute to it: its
# room then admits only them and its owner, who shared it first, and it shows only to them. The owner,
# or a maintainer of the project, changes who they are; someone taken off leaves the room at once.
migration!(36, [
    "ALTER TABLE room_notebooks ADD COLUMN owner_id INTEGER REFERENCES users(id) ON DELETE SET NULL",
    """CREATE TABLE room_members (
        room TEXT NOT NULL,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        PRIMARY KEY (room, user_id))"""])

# A notebook's source: the repository its hub has it in, so a hub that joins its room can check out the
# same commit and run the notebook with its project. Only what a repository's remote can hold is kept:
# its address, a commit, the notebook's path in it, and the names of files that hub changed without
# committing (never their content).
migration!(40, ["ALTER TABLE room_notebooks ADD COLUMN source TEXT NOT NULL DEFAULT ''"])

# An address another machine can fetch from: http(s), ssh or git, or `user@host:path`. Not a local path or file://.
const PUBLISHED_REMOTE = r"^(?:(?:https?|ssh|git)://[^\s/]+/\S+|[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:\S+)$"

_repository_path(p) = p isa AbstractString && 0 < length(p) <= 300 && !startswith(p, "/") && !occursin(r"[\\\x00-\x1f]", p) &&
                      !any(==(".."), split(p, '/'))

"""
    room_source(s) -> Union{Dict,Nothing}

Source `s`, a notebook's repository as its hub sends it, as a room keeps it: `remote` (an address
another machine can fetch from), `commit` (its full hash), `path` (the notebook's, in the repository)
and `changed` (up to 20 paths its hub has changed without committing); `nothing` when it is not one.
"""
function room_source(s)
    s isa AbstractDict || return nothing
    remote, commit, path = strip(string(get(s, "remote", ""))), lowercase(strip(string(get(s, "commit", "")))), strip(string(get(s, "path", "")))
    (length(remote) <= 300 && occursin(PUBLISHED_REMOTE, remote)) || return nothing
    occursin(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$", commit) || return nothing
    _repository_path(path) || return nothing
    ch = get(s, "changed", Any[])
    changed = String[String(x) for x in (ch isa AbstractVector ? ch : Any[]) if _repository_path(x)]
    return Dict{String,Any}("remote" => String(remote), "commit" => String(commit), "path" => String(path),
                            "changed" => changed[1:min(end, 20)])
end

"The source room `room`'s notebook was last given (see [`room_source`](@ref)), or `nothing`."
function room_source(kb::KB, room::AbstractString)
    s = scalar(kb, "SELECT source FROM room_notebooks WHERE room = ?", (room,))
    (s isa AbstractString && !isempty(s)) || return nothing
    return try JSON.parse(s) catch; nothing end
end

"How a person, or a notebook, may be seen: not at all, that they are in it, or with its outline and figure."
const SHOW_LEVELS = ("off", "visible", "details")
"How a person, or a notebook, may be joined: not at all, by asking, or straight away."
const DROP_LEVELS = ("no", "ask", "open")

_level(x, levels) = something(findfirst(==(x), levels), 1)
_most_private(xs, levels) = isempty(xs) ? first(levels) : levels[minimum(_level(x, levels) for x in xs)]

"""
    slate_settings(kb, uid) -> NamedTuple

Person `uid`'s choices: `(; show, drop_in)`, how they may be seen working in a notebook and joined there.
"""
function slate_settings(kb::KB, uid::Integer)
    r = query(kb, "SELECT slate_show, slate_drop_in FROM users WHERE id = ?", (uid,))
    isempty(r) && return (; show = "off", drop_in = "no")
    return (; show = String(only(r).slate_show), drop_in = String(only(r).slate_drop_in))
end

"Set person `uid`'s choices; an empty one is left as it is."
function set_slate_settings!(kb::KB, uid::Integer; show::AbstractString = "", drop_in::AbstractString = "")
    isempty(show) || show in SHOW_LEVELS || error("Being seen is one of $(join(SHOW_LEVELS, ", "))")
    isempty(drop_in) || drop_in in DROP_LEVELS || error("Being joined is one of $(join(DROP_LEVELS, ", "))")
    isempty(show) || execute!(kb, "UPDATE users SET slate_show = ? WHERE id = ?", (show, uid))
    isempty(drop_in) || execute!(kb, "UPDATE users SET slate_drop_in = ? WHERE id = ?", (drop_in, uid))
    return slate_settings(kb, uid)
end

"""
    room_notebook!(kb, caller, project, document; title, outline, show, drop_in, hub, address, source) -> NamedTuple

What `caller`'s page says of the notebook in `document`'s room of `project`, which they contribute to:
its `title`, `outline` (its section headings), its own `show` and `drop_in` (`""` to leave them to its
people), where it runs (`hub`: `hosted` or `own`) and, hosted, its `address` on the hub's host. They are
recorded as one of its contributors. `caller` may be the project's hosted hub, for a notebook it serves.
A `source` (see [`room_source`](@ref)) from someone the room admits replaces the one it had; without
one it stays. Returns `(; room, title, source)`, `source` the room's now, for those it admits.
"""
function room_notebook!(kb::KB, caller::Caller, project::AbstractString, document::AbstractString;
                        title::AbstractString = "", outline = String[], show::AbstractString = "",
                        drop_in::AbstractString = "", hub::AbstractString = "", address::AbstractString = "",
                        source = nothing)
    # The project's own hosted hub (`hosted_server`) speaks for the notebooks it serves.
    key = caller.via == :hosted_hub ? (collab_reaches(kb, caller, project) ? uppercase(strip(project)) : error("Not this project's server")) :
          need_project!(kb, caller, project, CONTRIBUTE)
    doc = strip(document)
    occursin(COLLAB_DOCUMENT, doc) || error("A document's id is letters, digits and . _ : -, up to 128")
    isempty(show) || show in SHOW_LEVELS || error("A notebook's being seen is one of $(join(SHOW_LEVELS, ", ")), or empty")
    isempty(drop_in) || drop_in in DROP_LEVELS || error("A notebook's being joined is one of $(join(DROP_LEVELS, ", ")), or empty")
    hub in ("", "hosted", "own") || error("A notebook runs on a hosted hub or its person's own")
    (isempty(address) || startswith(address, "/")) && !startswith(address, "//") || error("A hosted notebook's address is a path on its hub's host")
    heads = String[first(strip(String(h)), 120) for h in (outline isa AbstractVector ? outline : String[]) if h isa AbstractString][1:min(end, 60)]
    room = collab_room(key, doc)
    admitted = room_admits(kb, caller, room)
    src = admitted ? room_source(source) : nothing
    transaction(kb) do
        execute!(kb, """INSERT INTO room_notebooks (room, project, document, title, outline, show, drop_in, hub, address, changed_at, owner_id, source)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(room) DO UPDATE SET title = excluded.title, outline = excluded.outline, show = excluded.show,
                          drop_in = excluded.drop_in, hub = excluded.hub, address = excluded.address, changed_at = excluded.changed_at,
                          owner_id = coalesce(room_notebooks.owner_id, excluded.owner_id),
                          source = CASE WHEN excluded.source = '' THEN room_notebooks.source ELSE excluded.source END""",
                 (room, key, doc, first(strip(title), 200), JSON.json(heads), show, drop_in, hub, first(address, 300), now_iso(), caller.user_id,
                  src === nothing ? "" : JSON.json(src)))
        caller.user_id === nothing || execute!(kb, """INSERT INTO room_contributors (room, user_id, first_at, last_at) VALUES (?, ?, ?, ?)
                                                     ON CONFLICT(room, user_id) DO UPDATE SET last_at = excluded.last_at""",
                                               (room, caller.user_id, now_iso(), now_iso()))
    end
    return (; room, title = first(strip(title), 200), source = admitted ? room_source(kb, room) : nothing)
end

"The people room `room` is shared with by choice, by account id; empty when it is shared with its whole project."
room_members(kb::KB, room::AbstractString) =
    Int[Int(r.user_id) for r in query(kb, "SELECT user_id FROM room_members WHERE room = ? ORDER BY user_id", (room,))]

"The account that shared room `room` first, its owner, or `nothing`."
room_owner(kb::KB, room::AbstractString) =
    (o = scalar(kb, "SELECT owner_id FROM room_notebooks WHERE room = ?", (room,)); ismissing(o) || o === nothing ? nothing : Int(o))

"""
    room_admits(kb, caller, room) -> Bool

Whether room `room` admits `caller`, as far as its being shared goes (reaching its project is checked
apart): a room shared with its whole project admits everyone in it; one shared with chosen people,
them and its owner. A project's hosted hub is in all its rooms.
"""
function room_admits(kb::KB, caller::Caller, room::AbstractString)
    caller.via == :hosted_hub && return true
    chosen = room_members(kb, room)
    isempty(chosen) && return true
    caller.user_id === nothing && return false
    return caller.user_id in chosen || caller.user_id == room_owner(kb, room)
end

"""
    room_access(kb, caller, project, document) -> NamedTuple

Who `document`'s room in `project` is shared with: `(; owner, members, everyone, may_change)`,
`owner` and `members` account ids (`members` empty and `everyone` true when it is the whole
project's), and whether `caller` may change it (its owner, a maintainer of the project, or anyone
contributing to the project when the room has no owner yet).
"""
function room_access(kb::KB, caller::Caller, project::AbstractString, document::AbstractString)
    key = need_project!(kb, caller, project, CONTRIBUTE)
    room = collab_room(key, strip(document))
    owner, chosen = room_owner(kb, room), room_members(kb, room)
    may = project_access(kb, caller, key) >= MAINTAIN || owner === nothing || owner == caller.user_id
    return (; owner, members = chosen, everyone = isempty(chosen), may_change = may)
end

"""
    set_room_members!(kb, caller, project, document, members) -> NamedTuple

Share `document`'s room in `project` with the people `members` (account ids, each contributing to the
project), or with the whole project when `members` is empty. Its owner or a maintainer of the project
may; a room without an owner becomes `caller`'s. Whoever is in the room and no longer admitted is let
go from it. Returns [`room_access`](@ref) as it is now.
"""
function set_room_members!(kb::KB, caller::Caller, project::AbstractString, document::AbstractString, members)
    key = need_project!(kb, caller, project, CONTRIBUTE)
    doc = strip(document)
    occursin(COLLAB_DOCUMENT, doc) || error("A document's id is letters, digits and . _ : -, up to 128")
    room_access(kb, caller, key, doc).may_change ||
        not_permitted("Not permitted: who a notebook is shared with is for whoever shared it, or a maintainer of $key")
    ids = unique(Int[Int(m) for m in members])
    for uid in ids
        project_access(kb, account_caller(kb, uid, :session), key) >= CONTRIBUTE ||
            error("Account $uid does not contribute to $key, so a notebook of it cannot be shared with them")
    end
    room = collab_room(key, doc)
    transaction(kb) do
        execute!(kb, """INSERT INTO room_notebooks (room, project, document, changed_at, owner_id) VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(room) DO UPDATE SET owner_id = coalesce(room_notebooks.owner_id, excluded.owner_id)""",
                 (room, key, doc, now_iso(), caller.user_id))
        execute!(kb, "DELETE FROM room_members WHERE room = ?", (room,))
        foreach(uid -> execute!(kb, "INSERT INTO room_members (room, user_id) VALUES (?, ?)", (room, uid)), ids)
    end
    gone = lock(() -> [p for p in COLLAB_PEERS if p.room == room], COLLAB_LOCK)
    foreach(p -> room_admits(kb, p.caller, room) || collab_close(p, "This notebook is no longer shared with you"), gone)
    return room_access(kb, caller, key, doc)
end

"How often a notebook's figure is taken, at most."
const SHOT_SECONDS = 60
"The largest figure kept."
const SHOT_MAX_BYTES = 300_000

"""
    room_shot!(kb, caller, project, document, bytes, type) -> Bool

Keep `bytes`, a PNG or JPEG of the notebook's latest figure, for its card with details. At most once a
minute: an earlier one is kept and `false` returned.
"""
function room_shot!(kb::KB, caller::Caller, project::AbstractString, document::AbstractString, bytes::AbstractVector{UInt8}, type::AbstractString)
    key = need_project!(kb, caller, project, CONTRIBUTE)
    type in ("image/png", "image/jpeg") || error("A notebook's figure is a PNG or a JPEG")
    length(bytes) <= SHOT_MAX_BYTES || error("A notebook's figure is at most $(SHOT_MAX_BYTES ÷ 1000) kB")
    room = collab_room(key, strip(document))
    last = scalar(kb, "SELECT shot_at FROM room_notebooks WHERE room = ?", (room,))
    ismissing(last) && isempty(query(kb, "SELECT 1 FROM room_notebooks WHERE room = ?", (room,))) && error("No notebook is known in that room yet")
    !ismissing(last) && last !== nothing && (now(UTC) - DateTime(String(last)[1:19])) < Second(SHOT_SECONDS) && return false
    execute!(kb, "UPDATE room_notebooks SET shot = ?, shot_type = ?, shot_at = ? WHERE room = ?", (Vector{UInt8}(bytes), type, now_iso(), room))
    return true
end

"Whether room socket `p` is a notebook page's: a page announces itself in the room, a hub's link does not. Called holding `COLLAB_LOCK`."
room_page(p) = !isempty(p.ids)

"""
    room_presence() -> Dict{String,Vector{NamedTuple}}

Who is in each room now, by room: `(; user_id, name, since, server)` for each socket's person, the
earliest first; `server` for a project's hosted hub. A person is in a room while a page of theirs is
open in it (see [`room_page`](@ref)): their hub stays linked to the room as long as it has the
notebook loaded, whether anyone has it open or not.
"""
function room_presence()
    peers = lock(() -> [p for p in COLLAB_PEERS if room_page(p) || p.caller.via == :hosted_hub], COLLAB_LOCK)
    out = Dict{String,Vector{NamedTuple}}()
    for p in sort(peers; by = p -> p.since)
        push!(get!(Vector{NamedTuple}, out, p.room), (; user_id = p.caller.user_id, name = p.who, since = p.since, server = p.caller.via == :hosted_hub))
    end
    return out
end

"""
    working_now(kb, viewer; presence = room_presence()) -> Vector{NamedTuple}

The notebooks being worked on now that `viewer` may see: one card for each room with someone in it, of
a project they can see, whose notebook or people let it be seen. Each `(; project, room, document,
title, people, others, server, changed_at, drop_in, hub, address, details)`: `people` those who let
themselves be named (`(; name, since)`), `others` how many more there are, `server` whether its project's
hosted hub is in it, `drop_in` how it may be joined, and `details` (its `outline`, whether it has a
`shot`, its `contributors`) when it is shown with them, else `nothing`. A viewer in the room sees it
whatever its settings.
"""
function working_now(kb::KB, viewer::Caller; presence = room_presence())
    cards = NamedTuple[]
    seen = Dict{String,Bool}()
    for (room, here) in sort!(collect(presence); by = first)
        project = String(split(room, '/'; limit = 2)[1])
        get!(() -> project_access(kb, viewer, project) >= VIEW, seen, project) || continue
        room_admits(kb, viewer, room) || continue          # shared with chosen people: shown to them
        nb = query(kb, "SELECT * FROM room_notebooks WHERE room = ?", (room,))
        nb = isempty(nb) ? nothing : only(nb)
        persons = unique(x -> x.user_id, [x for x in here if !x.server && x.user_id !== nothing])
        choices = Dict(x.user_id => slate_settings(kb, x.user_id) for x in persons)
        own_show = nb === nothing ? "" : String(nb.show)
        show = !isempty(own_show) ? own_show : _most_private([choices[x.user_id].show for x in persons], SHOW_LEVELS)
        mine = viewer.user_id !== nothing && any(x -> x.user_id == viewer.user_id, persons)
        (show == "off" && !mine) && continue
        named = [(; name = x.name, since = x.since) for x in persons if choices[x.user_id].show != "off" || x.user_id == viewer.user_id]
        own_drop = nb === nothing ? "" : String(nb.drop_in)
        drop_in = !isempty(own_drop) ? own_drop : _most_private([choices[x.user_id].drop_in for x in persons], DROP_LEVELS)
        details = nothing
        if show == "details" || (mine && nb !== nothing)
            contributors = [String(r.name) for r in query(kb, """SELECT COALESCE(NULLIF(u.name, ''), u.email) AS name FROM room_contributors c
                                                                JOIN users u ON u.id = c.user_id WHERE c.room = ? ORDER BY c.first_at""", (room,))]
            details = (; outline = nb === nothing ? String[] : String.(JSON.parse(String(nb.outline))),
                         shot = nb !== nothing && !ismissing(nb.shot) && nb.shot !== nothing, contributors)
        end
        push!(cards, (; project, room, document = String(split(room, '/'; limit = 2)[2]),
                        title = nb === nothing ? "" : String(nb.title), people = named, others = length(persons) - length(named),
                        server = any(x -> x.server, here), changed_at = nb === nothing ? "" : String(nb.changed_at),
                        drop_in, hub = nb === nothing ? "" : String(nb.hub), address = nb === nothing ? "" : String(nb.address), details))
    end
    return cards
end

"The figure of `room`'s notebook, when `viewer` may see it with details: `(; bytes, type)`, or `nothing`."
function room_shot(kb::KB, viewer::Caller, room::AbstractString; presence = room_presence())
    any(c -> c.room == room && c.details !== nothing && c.details.shot, working_now(kb, viewer; presence)) || return nothing
    r = only(query(kb, "SELECT shot, shot_type FROM room_notebooks WHERE room = ?", (room,)))
    return (; bytes = Vector{UInt8}(r.shot), type = String(r.shot_type))
end

"Where a visitor joins card `c`'s notebook: through the knowledge base to its project's hub, for a hosted one; else `\"\"`."
function join_address(kb::KB, c)
    s = hosted_slate(kb)
    (c.hub == "hosted" && s !== nothing && c.project in s.projects && !isempty(c.address)) || return ""
    return kb.config.shared.base_url * "/hosted/enter?to=" * HTTP.escapeuri("https://$(slate_host(s, c.project))$(c.address)")
end

# ── Asking to join ────────────────────────────────────────────────────────────────────────────────
# A notebook whose people ask to be asked first: the visitor's ask reaches the pages in its room over
# their sockets (`knock`), the first of them to answer decides (`knock-answer`, see collab_message!), and
# the visitor's page asks after the answer. An unanswered ask lapses.

const KNOCKS = Dict{String,NamedTuple}()     # id → (; room, user_id, name, at, answer)
const KNOCK_SECONDS = 300

"""
    knock!(kb, caller, project, document) -> String

`caller`, who may contribute to `project`, asks the people in `document`'s room to let them join. The
ask goes to the pages in the room; returns its id, to ask after its answer with [`knock_answer`](@ref).
"""
function knock!(kb::KB, caller::Caller, project::AbstractString, document::AbstractString)
    key = need_project!(kb, caller, project, CONTRIBUTE)
    caller.user_id === nothing && error("Asking to join belongs to accounts")
    room = collab_room(key, strip(document))
    room_admits(kb, caller, room) || not_found("Nobody is in that notebook now")     # shared with others: not known to them
    pages = lock(() -> [p for p in COLLAB_PEERS if p.room == room && room_page(p) && p.caller.via != :hosted_hub && p.caller.user_id != caller.user_id], COLLAB_LOCK)
    isempty(pages) && error("Nobody is in that notebook now")
    id = bytes2hex(rand(SECRET_RNG, UInt8, 12))
    lock(COLLAB_LOCK) do
        filter!(((_, k),) -> time() - k.at < KNOCK_SECONDS, KNOCKS)
        KNOCKS[id] = (; room, user_id = caller.user_id, name = caller_name(caller), at = time(), answer = "")
    end
    msg = JSON.json(Dict("type" => "knock", "id" => id, "name" => caller_name(caller)))
    foreach(p -> collab_send(p, msg), pages)
    return id
end

"The answer to ask `id` of `caller`'s: `waiting`, `yes`, `no`, or `gone` (lapsed, or not theirs)."
function knock_answer(caller::Caller, id::AbstractString)
    k = lock(() -> get(KNOCKS, id, nothing), COLLAB_LOCK)
    (k === nothing || k.user_id != caller.user_id || time() - k.at >= KNOCK_SECONDS) && return "gone"
    return isempty(k.answer) ? "waiting" : k.answer
end

# The answer page `p` gives to ask `id`: taken from a person in the ask's room, the first answer only.
# The others in the room are told it was answered, so their prompts go.
function knock_answered!(p, id, answer)
    (answer in ("yes", "no") && p.caller.via != :hosted_hub) || return
    done = lock(COLLAB_LOCK) do
        k = get(KNOCKS, id, nothing)
        (k === nothing || k.room != p.room || !isempty(k.answer)) && return false
        KNOCKS[id] = merge(k, (; answer))
        true
    end
    done || return
    msg = JSON.json(Dict("type" => "knock-answered", "id" => id, "answer" => answer, "by" => p.who))
    foreach(q -> collab_send(q, msg), lock(() -> [q for q in COLLAB_PEERS if q.room == p.room], COLLAB_LOCK))
end

route!("POST", "/api/projects/:key/collab/knock"; need = "tasks.edit", project = CONTRIBUTE) do c
    (; id = knock!(c.kb, c.caller, c[:key], String(get(json_body(c), "document", ""))))
end

route!("GET", "/api/collab/knock/:id"; need = "tasks.edit") do c
    (; answer = knock_answer(c.caller, c[:id]))
end

"Where a visitor opens card `c`'s notebook on its project's hosted hub, joining its room there; `\"\"` when its project has none."
function server_join_address(kb::KB, c)
    s = hosted_slate(kb)
    (s !== nothing && c.project in s.projects) || return ""
    q = "kb=" * HTTP.escapeuri(kb.config.shared.base_url) * "&project=" * HTTP.escapeuri(c.project) *
        "&document=" * HTTP.escapeuri(c.document) * "&title=" * HTTP.escapeuri(c.title)
    return kb.config.shared.base_url * "/hosted/enter?to=" * HTTP.escapeuri("https://$(slate_host(s, c.project))/collab/join?$q")
end

route!("GET", "/api/collab/working"; need = "tasks.view") do c
    on = collab_on(c.kb)
    cards = on ? working_now(c.kb, c.caller) : NamedTuple[]
    # The knowledge base's own address, for a visitor's hub to ask for its ticket at: the configured one,
    # else the API's under `zemi dev` (whose server forwards with the browser's host), else the one this
    # request came to.
    base, host = c.kb.config.shared.base_url, HTTP.header(c.req, "Host", "localhost")
    kb = !isempty(base) ? base : (!isempty(DEV_API[]) && DEV_URL[] == "http://$host") ? DEV_API[] : "http://$host"
    # What the person has not read of each notebook's thread in its project's chat (project_chat.jl).
    unread(x) = chat_reads(c.kb, c.caller, x.project, x.document) ? chat_unread(c.kb, c.caller, x.project, x.document) : 0
    (; on, kb, cards = [(; x..., join = x.drop_in == "no" ? "" : join_address(c.kb, x),
                           server_join = x.drop_in == "no" ? "" : server_join_address(c.kb, x), unread = unread(x)) for x in cards])
end

route!("POST", "/api/me/slate"; need = "tasks.view") do c
    uid = c.caller.user_id
    uid === nothing && error("These choices belong to accounts; run for one person, the knowledge base has none")
    c.caller.admin === nothing || not_permitted("Not permitted while viewing as someone: their choices are theirs")
    b = json_body(c)
    set_slate_settings!(c.kb, uid; show = String(get(b, "show", "")), drop_in = String(get(b, "drop_in", "")))
end

route!("POST", "/api/projects/:key/collab/notebook"; need = "tasks.edit", project = CONTRIBUTE) do c
    b = json_body(c)
    room_notebook!(c.kb, c.caller, c[:key], String(get(b, "document", "")); title = String(get(b, "title", "")),
                   outline = get(b, "outline", String[]), show = String(get(b, "show", "")), drop_in = String(get(b, "drop_in", "")),
                   hub = String(get(b, "hub", "")), address = String(get(b, "address", "")), source = get(b, "source", nothing))
end

route!("POST", "/api/projects/:key/collab/shot"; need = "tasks.edit", project = CONTRIBUTE) do c
    (; kept = room_shot!(c.kb, c.caller, c[:key], get(c.params, "document", ""), c.req.body, HTTP.header(c.req, "Content-Type", "")))
end

route!("GET", "/api/projects/:key/collab/shot"; need = "tasks.view", project = VIEW) do c
    s = room_shot(c.kb, c.caller, collab_room(c[:key], get(c.params, "document", "")))
    s === nothing ? HTTP.Response(404) : HTTP.Response(200, ["Content-Type" => s.type, "Cache-Control" => "private, max-age=60"], s.bytes)
end
