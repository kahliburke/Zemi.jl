# Writing a document together: where the browsers of the people editing it find each other. A
# WebSocket at `/api/collab` carries the handshake of their direct connections (y-webrtc's signaling:
# subscribe, publish, ping) and relays the document's updates between browsers that cannot connect
# directly, on topics under the document's room. A browser comes in with a ticket its Slate hub asked
# for on its behalf, so no key reaches the page. A ticket admits to one room, and whoever it was made
# for must still reach the room's project each time it is used.

"Whether people write notebooks together here: `[slate] shared`, or hosted notebooks."
collab_on(kb::KB) = kb.config.slate.shared || slate_hosted(kb.config.slate)

"A room's name: the project's key and the document's id, `KEY/doc-id`."
collab_room(project::AbstractString, document::AbstractString) = uppercase(strip(project)) * "/" * strip(document)

const COLLAB_DOCUMENT = r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$"

"How long a ticket admits its browser, reconnecting included."
const COLLAB_TICKET_HOURS = 12

"The largest message a browser may send."
const COLLAB_MAX_FRAME = 1 << 20

struct CollabTicket
    caller::Caller
    room::String
    project::String
    expires::DateTime
end

mutable struct CollabPeer
    const ws::HTTP.WebSockets.WebSocket
    const room::String
    const who::String
    const since::String
    const topics::Set{String}
    const sending::ReentrantLock
    const caller::Caller
    const project::String
    const ids::Set{String}      # the page ids it announces itself by, for the others to drop it by
end

const COLLAB_TICKETS = Dict{String,CollabTicket}()
"Each topic's subscribers."
const COLLAB_TOPICS = Dict{String,Set{CollabPeer}}()
"Every open socket, subscribed to anything or not."
const COLLAB_PEERS = Set{CollabPeer}()
const COLLAB_LOCK = ReentrantLock()

"""
    collab_ticket!(kb, caller, project, document) -> NamedTuple

A ticket for `caller` to the room of `document` in `project`, which they must reach as a
contributor: `(; ticket, room, path, expires, name, rooms)`, `path` the WebSocket to open with
`?ticket=`, `name` theirs, for the others in the room to see, and `rooms` the project's rooms with
someone in them (see [`collab_rooms`](@ref)), so a copy whose document id differs is noticed.
"""
function collab_ticket!(kb::KB, caller::Caller, project::AbstractString, document::AbstractString)
    collab_on(kb) || error("Writing notebooks together is not turned on here ([slate] shared)")
    key = caller.via == :hosted_hub ? (collab_reaches(kb, caller, project) ? uppercase(strip(project)) : error("Not this project's server")) :
          need_project!(kb, caller, project, CONTRIBUTE)
    doc = strip(document)
    occursin(COLLAB_DOCUMENT, doc) || error("A document's id is letters, digits and . _ : -, up to 128")
    room = collab_room(key, doc)
    room_admits(kb, caller, room) ||
        not_permitted("Not permitted: this notebook of $key is shared with chosen people, and you are not one of them")
    ticket = bytes2hex(rand(SECRET_RNG, UInt8, 24))
    expires = now(UTC) + Hour(COLLAB_TICKET_HOURS)
    lock(COLLAB_LOCK) do
        filter!(((_, t),) -> t.expires > now(UTC), COLLAB_TICKETS)
        COLLAB_TICKETS[ticket] = CollabTicket(caller, room, key, expires)
    end
    return (; ticket, room, path = "/api/collab", expires = iso(expires), name = caller_name(caller), rooms = collab_rooms(key))
end

"The ticket `ticket` names, if it is current and its caller still reaches its project as a contributor."
function collab_admit(kb::KB, ticket::AbstractString)
    t = lock(() -> get(COLLAB_TICKETS, ticket, nothing), COLLAB_LOCK)
    (t === nothing || t.expires <= now(UTC)) && return nothing
    collab_reaches(kb, t.caller, t.project) || return nothing
    room_admits(kb, t.caller, t.room) || return nothing
    return t
end

"Whether `topic` is one of room `room`'s: the room itself (y-webrtc's), or `room#anything` (the relay's)."
collab_topic_ok(room::AbstractString, topic) = topic isa AbstractString && (topic == room || startswith(topic, room * "#"))

function collab_send(p::CollabPeer, msg::AbstractString)
    try
        lock(() -> HTTP.WebSockets.send(p.ws, msg), p.sending)
    catch
        # A peer gone: its own loop ends and unsubscribes it.
    end
end

function collab_unsubscribe!(p::CollabPeer, topic::AbstractString)
    s = get(COLLAB_TOPICS, topic, nothing)
    s === nothing && return
    delete!(s, p)
    isempty(s) && delete!(COLLAB_TOPICS, topic)
    delete!(p.topics, topic)
end

"""
    collab_message!(p, raw; kb = nothing)

Act on one message from peer `p`, as y-webrtc's signaling server does: `subscribe` and
`unsubscribe` to the room's topics, `publish` to a topic it is subscribed to (sent on to its other
subscribers, with `clients`, how many there are), and `ping`. With `kb`, also the project's chat
(`chat`, `chat-history`, `chat-delete`, `chat-seen`; see project_chat.jl). Anything else is ignored.
"""
function collab_message!(p::CollabPeer, raw; kb::Union{KB,Nothing} = nothing)
    m = try JSON.parse(raw isa AbstractString ? raw : String(copy(raw))) catch; nothing end
    m isa AbstractDict || return
    kind = get(m, "type", "")
    if kind == "subscribe" || kind == "unsubscribe"
        topics = get(m, "topics", nothing)
        topics isa AbstractVector || return
        lock(COLLAB_LOCK) do
            for t in topics
                collab_topic_ok(p.room, t) || continue
                if kind == "subscribe"
                    push!(get!(Set{CollabPeer}, COLLAB_TOPICS, t), p)
                    push!(p.topics, t)
                else
                    collab_unsubscribe!(p, t)
                end
            end
        end
    elseif kind == "publish"
        topic = get(m, "topic", nothing)
        data = get(m, "data", nothing)
        if data isa AbstractDict && get(data, "type", "") in ("announce", "here") && get(data, "from", nothing) isa AbstractString
            lock(() -> length(p.ids) < 16 && push!(p.ids, data["from"]), COLLAB_LOCK)
        end
        others = lock(COLLAB_LOCK) do
            topic isa AbstractString && topic in p.topics || return CollabPeer[]
            [q for q in COLLAB_TOPICS[topic] if q !== p]
        end
        isempty(others) && return
        m["clients"] = length(others) + 1
        msg = JSON.json(m)
        foreach(q -> collab_send(q, msg), others)
    elseif kind == "ping"
        collab_send(p, """{"type":"pong"}""")
    elseif kind == "knock-answer"                 # someone in the room answers an ask to join (working_now.jl)
        knock_answered!(p, string(get(m, "id", "")), string(get(m, "answer", "")))
    elseif kb !== nothing && kind in ("chat", "chat-history", "chat-delete", "chat-seen")
        collab_chat!(kb, p, m)
    end
end

"""
    collab_socket(kb, stream)

Answer a WebSocket to `/api/collab?ticket=…`: refused (403) without a current ticket, else a peer of
the ticket's room until it closes.
"""
function collab_socket(kb::KB, stream::HTTP.Stream)
    params = HTTP.queryparams(HTTP.URI(stream.message.target))
    t = collab_admit(kb, get(params, "ticket", ""))
    if t === nothing
        HTTP.setstatus(stream, 403)
        HTTP.startwrite(stream)
        write(stream, "No current ticket for this document")
        return
    end
    # From any page: the notebook's is its hub's, another origin than this, and the ticket is what admits it.
    HTTP.WebSockets.upgrade(stream; maxframesize = COLLAB_MAX_FRAME, check_origin = (_...) -> true) do ws
        p = CollabPeer(ws, t.room, caller_name(t.caller), now_iso(), Set{String}(), ReentrantLock(), t.caller, t.project, Set{String}())
        lock(() -> push!(COLLAB_PEERS, p), COLLAB_LOCK)
        try
            for raw in ws
                collab_message!(p, raw; kb)
            end
        catch e
            e isa HTTP.WebSockets.WebSocketError || @warn "A collaboration socket failed" room = t.room exception = e
        finally
            lock(COLLAB_LOCK) do
                foreach(topic -> collab_unsubscribe!(p, topic), collect(p.topics))
                delete!(COLLAB_PEERS, p)
            end
        end
    end
end

"""
    collab_rooms(project) -> Vector{NamedTuple}

The rooms of `project` with someone in them now: `(; room, document, people)`, `people` each
`(; name, since)`, the earliest first.
"""
function collab_rooms(project::AbstractString)
    key = uppercase(strip(project))
    peers = lock(COLLAB_LOCK) do
        unique(q for (topic, s) in COLLAB_TOPICS if startswith(topic, key * "/") for q in s)
    end
    rooms = Dict{String,Vector{CollabPeer}}()
    foreach(q -> push!(get!(Vector{CollabPeer}, rooms, q.room), q), peers)
    return [(; room, document = String(split(room, '/'; limit = 2)[2]),
              people = [(; name = q.who, since = q.since) for q in sort(ps; by = q -> q.since)])
            for (room, ps) in sort!(collect(rooms); by = first)]
end

"""
    service_handler(kb, respond) -> stream handler

The service's handler: a WebSocket to `/api/collab` answered by [`collab_socket`](@ref), every other
request by `respond(req)`.
"""
function service_handler(kb::KB, respond)
    plain = HTTP.streamhandler(respond)
    return function (stream::HTTP.Stream)
        target = stream.message.target
        collab = HTTP.WebSockets.isupgrade(stream.message) && HTTP.URI(target).path == "/api/collab"
        collab ? Base.invokelatest(collab_socket, kb, stream) : plain(stream)
    end
end

# ── Access ending ─────────────────────────────────────────────────────────────────────────────────
# A ticket and a socket are checked when they are used, but a socket stays open, and a page keeps its
# hosted hub's session, long after. So when someone no longer reaches a project (taken off it, a role
# or its permissions changed, their account disabled or their token revoked), what they hold there
# ends too: their sockets in its rooms close with a reason the page shows, their tickets and hosted
# sessions go, and the hosted hub is told to close its sockets for them. Changes to who reaches what
# call `access_changed!`; a check every minute catches anything else.

"Whether `caller`, as they are now, may write in `project`'s rooms."
function collab_reaches(kb::KB, caller::Caller, project::AbstractString)
    if caller.via == :hosted_hub                # a project's hosted hub, in its own project while it is hosted
        key = uppercase(strip(project))
        return caller.projects !== nothing && key in caller.projects && hosted_for(kb, key)
    end
    return project_access(kb, current_caller(kb, caller), project) >= CONTRIBUTE
end

"The close code of a room socket whose person no longer reaches its project; its reason says so."
const COLLAB_ACCESS_ENDED = 4403

# Close `p`'s socket, and tell the others in its room to drop its page, with any direct connection
# they have to it: that one does not pass through here. Only this service sends `removed`; a page's own
# messages reach the others as `publish`.
function collab_close(p::CollabPeer, why::AbstractString)
    try
        lock(() -> HTTP.WebSockets.close(p.ws, HTTP.WebSockets.CloseFrameBody(COLLAB_ACCESS_ENDED, why)), p.sending)
    catch
        # Already closing: its own loop ends and takes it out.
    end
    others, ids = lock(COLLAB_LOCK) do
        [q for q in COLLAB_PEERS if q.room == p.room && q !== p], collect(p.ids)
    end
    isempty(ids) && return
    msg = JSON.json(Dict("type" => "removed", "ids" => ids))
    foreach(q -> collab_send(q, msg), others)
end

"""
    collab_recheck!(kb) -> Set{Tuple{Int,String}}

Check again everyone holding a room socket, a ticket or a hosted hub's session, and end what each
no longer reaches. Returns `(user id, project)` for each person whose access to a project ended and
who held something there.
"""
function collab_recheck!(kb::KB)
    memo = Dict{Tuple{Caller,String},Bool}()
    reaches(c, project) = get!(() -> collab_reaches(kb, c, project), memo, (c, project))
    ended = Set{Tuple{Int,String}}()
    note(c, project) = c.user_id === nothing || push!(ended, (c.user_id, project))
    for p in lock(() -> collect(COLLAB_PEERS), COLLAB_LOCK)
        reaches(p.caller, p.project) && continue
        note(p.caller, p.project)
        collab_close(p, "You can no longer write in $(p.project)")
    end
    tickets = lock(() -> collect(COLLAB_TICKETS), COLLAB_LOCK)
    gone = [k for (k, t) in tickets if t.expires <= now(UTC) || !reaches(t.caller, t.project)]
    lock(() -> foreach(k -> delete!(COLLAB_TICKETS, k), gone), COLLAB_LOCK)
    union!(ended, hosted_recheck!(kb))
    return ended
end

"""
    access_changed!(kb)

Someone may no longer reach a project: end what they held there (see [`collab_recheck!`](@ref)),
and tell the hosted hub whose access ended.
"""
function access_changed!(kb::KB)
    ended = try
        collab_recheck!(kb)
    catch e
        @warn "Ending the connections of people who lost access failed" exception = e
        return nothing
    end
    isempty(ended) || hosted_access_ended(kb, ended)
    return nothing
end

"Check who reaches what every `seconds`, for changes nothing announced; the task."
follow_access(kb::KB; seconds::Real = 60) = Threads.@spawn while !STOPPING[]
    pause(seconds)
    STOPPING[] && break
    access_changed!(kb)
end

# ── Hubs' keys ────────────────────────────────────────────────────────────────────────────────────
# A participant's Slate hub has a long-term CURVE key pair; when one hub reaches another's worker, the
# key says whose hub is asking. The knowledge base vouches for keys: a hub registers its public key
# for the person signed in, and the key counts in a room while that person may contribute to its
# project and has not revoked it. Taking someone off the project, or their account, takes their keys
# out of every room with them.

migration!(34, ["""CREATE TABLE hub_keys (
    key TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    label TEXT NOT NULL DEFAULT '',
    added_at TEXT NOT NULL,
    seen_at TEXT NOT NULL,
    revoked_at TEXT)"""])

"A CURVE public key in Z85: 40 characters of its alphabet."
const HUB_KEY = r"^[0-9a-zA-Z.\-:+=^!/*?&<>()\[\]{}@%$#]{40}$"

"""
    register_hub_key!(kb, caller, key; label = "") -> NamedTuple

Record `key` (a CURVE public key, Z85) as a hub of `caller`'s, or note it seen again: `(; key,
label)`. Refused for a key another person registered, and for a caller without an account.
"""
function register_hub_key!(kb::KB, caller::Caller, key::AbstractString; label::AbstractString = "")
    k = strip(key)
    occursin(HUB_KEY, k) || error("A hub's key is a CURVE public key in Z85, 40 characters")
    uid = caller.user_id
    uid === nothing && error("A hub's key belongs to an account, and this caller has none")
    l = first(strip(label), 80)
    transaction(kb) do
        had = query(kb, "SELECT user_id, revoked_at FROM hub_keys WHERE key = ?", (k,))
        if isempty(had)
            execute!(kb, "INSERT INTO hub_keys (key, user_id, label, added_at, seen_at) VALUES (?, ?, ?, ?, ?)",
                     (k, uid, l, now_iso(), now_iso()))
        else
            only(had).user_id == uid || not_permitted("That hub key is someone else's")
            ismissing(only(had).revoked_at) || not_permitted("That hub key was revoked: make the hub a new one")
            execute!(kb, "UPDATE hub_keys SET seen_at = ?, label = CASE WHEN ? = '' THEN label ELSE ? END WHERE key = ?",
                     (now_iso(), l, l, k))
        end
    end
    return (; key = String(k), label = String(scalar(kb, "SELECT label FROM hub_keys WHERE key = ?", (k,))))
end

"Revoke hub key `key` of `caller`'s: it counts in no room from now on. Returns whether it was theirs."
function revoke_hub_key!(kb::KB, caller::Caller, key::AbstractString)
    caller.user_id === nothing && return false
    changed!(kb, "UPDATE hub_keys SET revoked_at = ? WHERE key = ? AND user_id = ? AND revoked_at IS NULL",
             (now_iso(), strip(key), caller.user_id)) > 0
end

"""
    room_hub_keys(kb, project) -> Vector{NamedTuple}

The hub keys that count in `project`'s rooms: those not revoked, of people who may contribute to the
project now, and the project's hosted hub's when it has one (`user_id` 0). `(; key, name, label, user_id)` each.
"""
function room_hub_keys(kb::KB, project::AbstractString)
    out = NamedTuple[]
    for r in query(kb, """SELECT h.key, h.label, h.user_id, u.name, u.email FROM hub_keys h JOIN users u ON u.id = h.user_id
                          WHERE h.revoked_at IS NULL AND u.disabled = 0 ORDER BY u.name, h.added_at""")
        who = account_caller(kb, r.user_id, :session)
        project_access(kb, who, project) >= CONTRIBUTE || continue
        push!(out, (; key = String(r.key), name = isempty(r.name) ? String(r.email) : String(r.name),
                      label = String(r.label), user_id = Int(r.user_id)))
    end
    # The project's hosted hub, when it has one: the project's server.
    p = uppercase(strip(project))
    key = lock(() -> get(HOSTED_HUB_KEYS, p, ""), HOSTED_LOCK)
    hosted_for(kb, p) && !isempty(key) && push!(out, (; key, name = hosted_server(p).name, label = "server", user_id = 0))
    return out
end

"""
    collab_projects(kb, caller; remote = "") -> Vector{NamedTuple}

The projects whose notebooks `caller` may write in (they contribute to them), for their Slate hub to
offer: `(; key, name, codebase, members)`, each member `(; user_id, name, role)`. With `remote`, a git
repository's address (as the notebook's folder has it), `codebase` says whether the repository is one
of the project's codebases, and those projects come first.
"""
function collab_projects(kb::KB, caller::Caller; remote::AbstractString = "")
    url = isempty(strip(remote)) ? "" : clone_url(remote)
    matching = isempty(url) ? Set{String}() :
        Set(String(r.key) for r in query(kb, """SELECT p.key FROM project_codebases pc JOIN projects p ON p.id = pc.project_id
                                                JOIN papers d ON d.id = pc.codebase_id WHERE d.remote = ?""", (url,)))
    out = [(; key = p.key, name = p.name, codebase = p.key in matching,
              members = [(; m.user_id, name = isempty(m.name) ? m.email : m.name, m.role) for m in members(kb, p.key)])
           for p in projects(kb) if project_access(kb, caller, p.key) >= CONTRIBUTE]
    return sort!(out; by = p -> (!p.codebase, lowercase(p.name)))
end

# A hub's question: which projects may this person write notebooks in, and is one of them this
# notebook's codebase's.
route!("GET", "/api/collab/projects"; need = "tasks.edit") do c
    (; projects = collab_projects(c.kb, c.caller; remote = get(c.params, "remote", "")))
end

route!("POST", "/api/projects/:key/collab/ticket"; need = "tasks.edit", project = CONTRIBUTE) do c
    b = json_body(c)
    hub = String(get(b, "hub_key", ""))
    isempty(hub) || register_hub_key!(c.kb, c.caller, hub; label = String(get(b, "hub_label", "")))
    # Shared with chosen people from the start (working_now.jl): before the ticket, so the room is theirs.
    ms = get(b, "members", nothing)
    ms isa AbstractVector && set_room_members!(c.kb, c.caller, c[:key], String(get(b, "document", "")), ms)
    t = collab_ticket!(c.kb, c.caller, c[:key], String(get(b, "document", "")))
    # What the page says of the notebook, for Working now (working_now.jl).
    nb = get(b, "notebook", nothing)
    nb isa AbstractDict && room_notebook!(c.kb, c.caller, c[:key], String(get(b, "document", "")); title = String(get(nb, "title", "")),
        outline = get(nb, "outline", String[]), show = String(get(nb, "show", "")), drop_in = String(get(nb, "drop_in", "")),
        hub = String(get(nb, "hub", "")), address = String(get(nb, "address", "")), source = get(nb, "source", nothing))
    # A notebook the project's hosted hub keeps is in its room only while that hub runs.
    hub_starting = wake_room_hub!(c.kb, c.caller, c[:key], String(get(b, "document", "")))
    # The repository the notebook is in, for a hub that joined it to check out (working_now.jl).
    (; t..., hub_keys = room_hub_keys(c.kb, c[:key]), hub_starting, source = room_source(c.kb, t.room))
end

# Who a notebook's room is shared with, and changing it (working_now.jl).
route!("GET", "/api/projects/:key/collab/members"; need = "tasks.edit", project = CONTRIBUTE) do c
    room_access(c.kb, c.caller, c[:key], get(c.params, "document", ""))
end

route!("POST", "/api/projects/:key/collab/members"; need = "tasks.edit", project = CONTRIBUTE) do c
    b = json_body(c)
    ms = get(b, "members", Any[])
    ms isa AbstractVector || error("members is a list of account ids, empty for the whole project")
    set_room_members!(c.kb, c.caller, c[:key], String(get(b, "document", "")), ms)
end

# The notebooks a hosted project's hub keeps, for its page (hosted_slate.jl).
route!("GET", "/api/projects/:key/collab/notebooks"; need = "tasks.edit", project = CONTRIBUTE) do c
    (; hosted_project_notebooks(c.kb, c[:key])..., removed = removed_notebooks(c.kb, c[:key]), kb = c.kb.config.shared.base_url)
end

# A hosted notebook's revisions, the change one made, and putting one back (notebook_store.jl).
route!("GET", "/api/projects/:key/collab/notebooks/history"; need = "tasks.edit", project = CONTRIBUTE) do c
    path = String(get(c.params, "path", ""))
    safe_content_path(path) || error("Name a notebook file of the project")
    (; path, revisions = notebook_history(c.kb, c[:key], path))
end

route!("GET", "/api/projects/:key/collab/notebooks/diff"; need = "tasks.edit", project = CONTRIBUTE) do c
    id, against = (tryparse(Int, get(c.params, k, "")) for k in ("id", "against"))
    id === nothing && error("Name a revision by its id")
    (; diff = revision_diff(c.kb, c[:key], id; against = something(against, 0)))
end

route!("POST", "/api/projects/:key/collab/notebooks/restore"; need = "tasks.edit", project = CONTRIBUTE) do c
    id = get(json_body(c), "id", nothing)
    id isa Integer || error("Name a revision by its id")
    (; revision = restore_revision!(c.kb, c.caller, c[:key], id))
end

route!("GET", "/api/projects/:key/collab"; need = "tasks.view", project = VIEW) do c
    (; rooms = collab_rooms(c[:key]))
end

route!("GET", "/api/projects/:key/collab/keys"; need = "tasks.edit", project = CONTRIBUTE) do c
    (; keys = room_hub_keys(c.kb, c[:key]))
end

route!("POST", "/api/me/hub-keys"; need = "tasks.edit") do c
    b = json_body(c)
    register_hub_key!(c.kb, c.caller, String(get(b, "key", "")); label = String(get(b, "label", "")))
end

route!("POST", "/api/me/hub-keys/revoke"; need = "tasks.edit") do c
    (; revoked = revoke_hub_key!(c.kb, c.caller, String(get(json_body(c), "key", ""))))
end
