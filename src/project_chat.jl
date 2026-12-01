# A project's chat (ZEMI-418): its people talking to each other, in the project's own thread and in a
# thread for each notebook, kept here so whoever comes later can read back. The same messages are
# read and written on the project's page, beside a notebook in Slate (over the notebook's room socket,
# collab.jl) and by agents (the chat tools). Who wrote a message is always what the session, token or
# room ticket it came with says, never what the message says.
#
# Chat is not part of what the knowledge base knows: it is not searched, exported or published, and
# no agent is given it unless it reads a thread with the chat tools. A conversation worth keeping is
# made into a record of the project (`chat_record!`), which is then a document like any other.

migration!(38, [
    """CREATE TABLE project_messages (
        id INTEGER PRIMARY KEY,
        project TEXT NOT NULL,
        thread TEXT NOT NULL DEFAULT '',
        user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
        author TEXT NOT NULL,
        agent INTEGER NOT NULL DEFAULT 0,
        text TEXT NOT NULL,
        cell TEXT NOT NULL DEFAULT '',
        sent_at TEXT NOT NULL,
        deleted_at TEXT)""",
    "CREATE INDEX project_messages_thread ON project_messages (project, thread, id)",
    """CREATE TABLE project_chat_read (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        project TEXT NOT NULL,
        thread TEXT NOT NULL,
        last_id INTEGER NOT NULL,
        PRIMARY KEY (user_id, project, thread))"""])

"The longest message, in characters."
const CHAT_TEXT_MAX = 4000
"How many messages a page of a thread holds."
const CHAT_PAGE = 50

"""
    chat_thread(thread) -> String

A thread's name: `""` for the project's own thread, else the document id of a notebook (its room's).
"""
function chat_thread(thread::AbstractString)
    t = String(strip(thread))
    isempty(t) || occursin(COLLAB_DOCUMENT, t) || error("A thread is a notebook's document id, or empty for the project's own")
    return t
end

"""
    need_chat!(kb, caller, project, thread; post = false) -> (key, thread)

Refuse unless `caller` may read thread `thread` of `project` (`post`: and write in it). The project's
own thread is read by those who see the project and written by its contributors; a notebook's is its
room's, so a notebook shared with chosen people keeps its thread to them.
"""
function need_chat!(kb::KB, caller::Caller, project::AbstractString, thread::AbstractString; post::Bool = false)
    caller.via == :hosted_hub && not_permitted("Not permitted: a hub does not take part in a project's chat")
    th = chat_thread(thread)
    key = need_project!(kb, caller, project, post || !isempty(th) ? CONTRIBUTE : VIEW)
    isempty(th) || room_admits(kb, caller, collab_room(key, th)) ||
        not_permitted("Not permitted: this notebook of $key is shared with chosen people, and you are not one of them")
    return key, th
end

"Whether `caller` may read thread `thread` of `key` (see [`need_chat!`](@ref))."
chat_reads(kb::KB, caller::Caller, key::AbstractString, thread::AbstractString) =
    try need_chat!(kb, caller, key, thread); true catch e; e isa ErrorException || e isa Refusal || rethrow(); false end

function message_json(r)
    deleted = !ismissing(r.deleted_at)
    return Dict{String,Any}("id" => r.id, "project" => r.project, "thread" => r.thread, "author" => r.author,
                            "user_id" => coalesce(r.user_id, nothing), "agent" => r.agent == 1, "text" => deleted ? "" : r.text,
                            "cell" => deleted ? "" : r.cell, "sent_at" => r.sent_at, "deleted" => deleted)
end

"How `caller` is named as a message's author: their name, else their email."
chat_author(caller::Caller) = !isempty(caller.name) ? caller.name : !isempty(caller.email) ? caller.email : "someone"

const MESSAGE_COLUMNS = "id, project, thread, user_id, author, agent, text, cell, sent_at, deleted_at"

"""
    chat_messages(kb, caller, project, thread; before = 0, after = 0, limit = CHAT_PAGE) -> (; messages, more)

The messages of a thread, oldest first: the latest `limit`, or those before message id `before`, or
those after `after`. `more` says whether earlier ones are left. A deleted message keeps its place,
without its text.
"""
function chat_messages(kb::KB, caller::Caller, project::AbstractString, thread::AbstractString;
                       before::Integer = 0, after::Integer = 0, limit::Integer = CHAT_PAGE)
    key, th = need_chat!(kb, caller, project, thread)
    n = clamp(limit, 1, 200)
    rows = if after > 0
        query(kb, "SELECT $MESSAGE_COLUMNS FROM project_messages WHERE project = ? AND thread = ? AND id > ? ORDER BY id LIMIT ?",
              (key, th, after, n + 1))
    else
        reverse(query(kb, "SELECT $MESSAGE_COLUMNS FROM project_messages WHERE project = ? AND thread = ? AND id < ? ORDER BY id DESC LIMIT ?",
                      (key, th, before > 0 ? before : typemax(Int), n + 1)))
    end
    more = length(rows) > n
    more && (rows = after > 0 ? rows[1:n] : rows[2:end])
    return (; messages = [message_json(r) for r in rows], more)
end

# ── Telling those who look at a thread ───────────────────────────────────────────────────────────
# Pages in a notebook's room hear of a change on the room's socket, at once; the project's page asks
# again when its project's version changes (a long poll, `wait_chat`).

const CHAT_CHANGED = Threads.Condition()
const CHAT_VERSIONS = Dict{String,Int}()          # project => how many changes since this process started

"The version of `key`'s chat, which changes with each message posted or deleted."
chat_version(key::AbstractString) = lock(() -> get(CHAT_VERSIONS, key, 0), CHAT_CHANGED)

"""
    wait_chat(key, since; timeout = 25) -> Int

The version of `key`'s chat once it is no longer `since`, or after `timeout` seconds.
"""
function wait_chat(key::AbstractString, since::Integer; timeout::Real = 25)
    lock(CHAT_CHANGED) do
        get(CHAT_VERSIONS, key, 0) == since || return get(CHAT_VERSIONS, key, 0)
        t = Timer(_ -> lock(() -> notify(CHAT_CHANGED), CHAT_CHANGED), timeout)
        try
            while get(CHAT_VERSIONS, key, 0) == since && isopen(t)
                wait(CHAT_CHANGED)
            end
        finally
            close(t)
        end
        return get(CHAT_VERSIONS, key, 0)
    end
end

"""
    chat_changed!(key, thread, event)

Tell everyone looking at thread `thread` of `key`: the pages in the notebook's room (every room of the
project, for the project's own thread) get `event` on their socket, and the project's pages a new version.
"""
function chat_changed!(key::AbstractString, thread::AbstractString, event::AbstractDict)
    lock(() -> (CHAT_VERSIONS[key] = get(CHAT_VERSIONS, key, 0) + 1; notify(CHAT_CHANGED)), CHAT_CHANGED)
    ours = isempty(thread) ? (t -> startswith(t, key * "/") && endswith(t, "#chat")) : (t -> t == collab_room(key, thread) * "#chat")
    peers = lock(COLLAB_LOCK) do
        unique(q for (t, s) in COLLAB_TOPICS if ours(t) for q in s)
    end
    msg = JSON.json(event)
    foreach(q -> collab_send(q, msg), peers)
    return nothing
end

# ── Writing ──────────────────────────────────────────────────────────────────────────────────────

"""
    post_message!(kb, caller, project, thread, text; cell = "", agent = "") -> Dict

Post `text` to thread `thread` of `project` as `caller`, pointing at notebook cell `cell` (a notebook's
thread only). `agent`, given, is the name of the agent posting for `caller` ("Claude for Ada"), shown
as its author; the message is still `caller`'s, to delete.
"""
function post_message!(kb::KB, caller::Caller, project::AbstractString, thread::AbstractString, text::AbstractString;
                       cell::AbstractString = "", agent::AbstractString = "")
    key, th = need_chat!(kb, caller, project, thread; post = true)
    t = String(strip(text))
    isempty(t) && error("A message needs text")
    isvalid(t) && length(t) <= CHAT_TEXT_MAX || error("A message is text of at most $CHAT_TEXT_MAX characters")
    c = String(strip(cell))
    isempty(c) || (!isempty(th) && occursin(r"^[A-Za-z0-9_.:-]{1,128}$", c)) || error("A message points at a cell of its notebook, by the cell's id")
    author = isempty(agent) ? chat_author(caller) : String(agent)
    r = only(query(kb, """INSERT INTO project_messages (project, thread, user_id, author, agent, text, cell, sent_at)
                          VALUES (?, ?, ?, ?, ?, ?, ?, ?) RETURNING $MESSAGE_COLUMNS""",
                   (key, th, caller.user_id, author, isempty(agent) ? 0 : 1, t, c, now_iso())))
    m = message_json(r)
    chat_changed!(key, th, Dict("type" => "chat", "message" => m))
    return m
end

"""
    delete_message!(kb, caller, id) -> Dict

Delete message `id`, which must be `caller`'s own (an agent's for them counts as theirs). It keeps its
place in its thread, as deleted; its text is gone.
"""
function delete_message!(kb::KB, caller::Caller, id::Integer)
    rows = query(kb, "SELECT $MESSAGE_COLUMNS FROM project_messages WHERE id = ?", (id,))
    isempty(rows) && not_found("No message $id")
    r = only(rows)
    need_chat!(kb, caller, r.project, r.thread)
    mine = caller.user_id === nothing ? (ismissing(r.user_id) && r.author in (chat_author(caller), "Claude for " * chat_author(caller))) :
           isequal(r.user_id, caller.user_id)
    mine || not_permitted("Not permitted: only its author deletes a message")
    ismissing(r.deleted_at) || return message_json(r)
    r = only(query(kb, "UPDATE project_messages SET text = '', cell = '', deleted_at = ? WHERE id = ? RETURNING $MESSAGE_COLUMNS",
                   (now_iso(), id)))
    m = message_json(r)
    chat_changed!(r.project, r.thread, Dict("type" => "chat-deleted", "message" => m))
    return m
end

"Note that `caller` has read thread `thread` of `project` up to message `id`."
function chat_seen!(kb::KB, caller::Caller, project::AbstractString, thread::AbstractString, id::Integer)
    key, th = need_chat!(kb, caller, project, thread)
    caller.user_id === nothing && return nothing
    execute!(kb, """INSERT INTO project_chat_read (user_id, project, thread, last_id) VALUES (?, ?, ?, ?)
                    ON CONFLICT (user_id, project, thread) DO UPDATE SET last_id = max(last_id, excluded.last_id)""",
             (caller.user_id, key, th, id))
    return nothing
end

"How many messages of thread `thread` of `key` `caller` has not read: others', not deleted, after what they read last."
function chat_unread(kb::KB, caller::Caller, key::AbstractString, thread::AbstractString)
    caller.user_id === nothing && return 0
    last = coalesce(scalar(kb, "SELECT last_id FROM project_chat_read WHERE user_id = ? AND project = ? AND thread = ?",
                           (caller.user_id, key, thread)), 0)
    return Int(scalar(kb, """SELECT count(*) FROM project_messages WHERE project = ? AND thread = ? AND id > ? AND deleted_at IS NULL
                             AND (user_id IS NULL OR user_id != ?)""", (key, thread, last, caller.user_id)))
end

# ── The threads ──────────────────────────────────────────────────────────────────────────────────

"""
    chat_threads(kb, caller, project) -> Vector{Dict}

The threads of `project` `caller` may read: the project's own first, then each notebook's that has
messages, the latest talked in first. Each with its `thread`, `title`, how many messages, the latest
and how many `unread`; a notebook's also with its `hub` and, hosted, where to drop in (`join`).
"""
function chat_threads(kb::KB, caller::Caller, project::AbstractString)
    key = need_project!(kb, caller, project, VIEW)
    latest(th) = (r = query(kb, "SELECT $MESSAGE_COLUMNS FROM project_messages WHERE project = ? AND thread = ? AND deleted_at IS NULL ORDER BY id DESC LIMIT 1",
                            (key, th)); isempty(r) ? nothing : message_json(only(r)))
    count(th) = Int(scalar(kb, "SELECT count(*) FROM project_messages WHERE project = ? AND thread = ? AND deleted_at IS NULL", (key, th)))
    out = Dict{String,Any}[Dict("thread" => "", "title" => "$key", "messages" => count(""), "latest" => latest(""),
                                "unread" => chat_unread(kb, caller, key, ""))]
    rows = query(kb, """SELECT m.thread, max(m.id) AS last, n.title, n.hub, n.address, n.drop_in FROM project_messages m
                        LEFT JOIN room_notebooks n ON n.room = ? || '/' || m.thread
                        WHERE m.project = ? AND m.thread != '' GROUP BY m.thread ORDER BY last DESC""", (key, key))
    for r in rows
        chat_reads(kb, caller, key, r.thread) || continue
        card = (; project = key, hub = String(coalesce(r.hub, "")), address = String(coalesce(r.address, "")))
        push!(out, Dict("thread" => r.thread, "title" => String(coalesce(r.title, "")), "messages" => count(r.thread),
                        "latest" => latest(r.thread), "unread" => chat_unread(kb, caller, key, r.thread), "hub" => card.hub,
                        "join" => coalesce(r.drop_in, "") == "no" ? "" : join_address(kb, card)))
    end
    return out
end

# ── Keeping a conversation ───────────────────────────────────────────────────────────────────────

record_source!("chat"; label = "Made from a project's chat by one of its people", summarized = false,
               about = "a conversation from a project's chat, kept as a record by one of its people",
               arrives = "When someone keeps a conversation from a project's chat", api = PLUGIN_API)

"""
    chat_record!(kb, caller, project, thread; ids = nothing) -> String

Keep thread `thread` of `project` as a record of the project (see records.jl), or the messages of it
`ids` names: its messages in order, who wrote each and when, and the cells they point at. The record
is a document from then on, searched and read like any; the chat is left as it was. Its id.
"""
function chat_record!(kb::KB, caller::Caller, project::AbstractString, thread::AbstractString; ids = nothing)
    key, th = need_chat!(kb, caller, project, thread; post = true)
    rows = query(kb, "SELECT $MESSAGE_COLUMNS FROM project_messages WHERE project = ? AND thread = ? AND deleted_at IS NULL ORDER BY id",
                 (key, th))
    ids === nothing || (chosen = Set(Int(i) for i in ids); rows = filter(r -> r.id in chosen, rows))
    isempty(rows) && error("There are no messages to keep")
    name = isempty(th) ? key : (t = scalar(kb, "SELECT title FROM room_notebooks WHERE room = ?", (collab_room(key, th),));
                                ismissing(t) || isempty(t) ? "notebook $th" : "“$(t)”")
    when(r) = replace(first(r.sent_at, 16), "T" => " ")
    lines = ["**$(r.author)**, $(when(r))" * (isempty(r.cell) ? "" : " (on cell `$(r.cell)`)") * ":\n\n" * r.text for r in rows]
    day = first(first(rows).sent_at, 10)
    rec = Record(; key = "$key/$(isempty(th) ? "project" : th)/$(first(rows).id)-$(last(rows).id)",
                 title = "Chat on $name, $day", date = first(first(rows).sent_at, 19),
                 people = unique(String(r.author) for r in rows), projects = [key], access = "projects",
                 sections = [(; heading = "Conversation", text = join(lines, "\n\n"))])
    id, _ = put_record!(kb, "chat", rec; by = chat_author(caller))
    return id
end

# ── Routes ───────────────────────────────────────────────────────────────────────────────────────

route!("GET", "/api/projects/:key/chat/threads"; need = "tasks.view", project = VIEW) do c
    Dict("threads" => chat_threads(c.kb, c.caller, c[:key]), "version" => chat_version(uppercase(c[:key])))
end

route!("GET", "/api/projects/:key/chat"; need = "tasks.view", project = VIEW) do c
    r = chat_messages(c.kb, c.caller, c[:key], get(c.params, "thread", ""); before = int_param(c.params, "before", 0),
                      after = int_param(c.params, "after", 0), limit = int_param(c.params, "limit", CHAT_PAGE))
    Dict("messages" => r.messages, "more" => r.more)
end

route!("GET", "/api/projects/:key/chat/wait"; need = "tasks.view", project = VIEW, waits = true) do c
    Dict("version" => wait_chat(uppercase(c[:key]), int_param(c.params, "since", -1)))
end

route!("POST", "/api/projects/:key/chat"; need = "tasks.edit", project = CONTRIBUTE) do c
    b = json_body(c)
    post_message!(c.kb, c.caller, c[:key], String(get(b, "thread", "")), String(get(b, "text", "")); cell = String(get(b, "cell", "")))
end

route!("POST", "/api/projects/:key/chat/:id/delete"; need = "tasks.view", project = VIEW) do c
    m = delete_message!(c.kb, c.caller, parse(Int, c[:id]))
    m["project"] == uppercase(c[:key]) || not_found("No message $(c[:id]) in $(c[:key])")
    m
end

route!("POST", "/api/projects/:key/chat/seen"; need = "tasks.view", project = VIEW) do c
    b = json_body(c)
    chat_seen!(c.kb, c.caller, c[:key], String(get(b, "thread", "")), Int(get(b, "id", 0)))
    Dict("ok" => true)
end

route!("POST", "/api/projects/:key/chat/record"; need = "tasks.edit", project = CONTRIBUTE) do c
    b = json_body(c)
    ids = get(b, "ids", nothing)
    id = chat_record!(c.kb, c.caller, c[:key], String(get(b, "thread", "")); ids = ids isa AbstractVector ? ids : nothing)
    Dict("id" => id, "page" => document_page(id))
end

# ── The room socket's part (collab.jl) ───────────────────────────────────────────────────────────
# A page in a notebook's room reads and writes its notebook's thread and the project's own over the
# room's socket, as the person its ticket was made for: `chat`, `chat-history`, `chat-delete` and
# `chat-seen`. It hears of others' messages there too, on the room's `#chat` topic.

"Act on a chat message from room peer `p` (see `collab_message!`), answering on its socket."
function collab_chat!(kb::KB, p, m::AbstractDict)
    kind = get(m, "type", "")
    doc = String(split(p.room, '/'; limit = 2)[2])
    # A page names the project's own thread or its own notebook's, nothing else.
    thread = get(m, "thread", "") == "" ? "" : doc
    answer(d) = collab_send(p, JSON.json(d))
    try
        if kind == "chat"
            post_message!(kb, p.caller, p.project, thread, string(get(m, "text", "")); cell = string(get(m, "cell", "")))
        elseif kind == "chat-history"
            before = get(m, "before", 0)
            r = chat_messages(kb, p.caller, p.project, thread; before = before isa Integer ? before : 0)
            key = uppercase(p.project)
            answer(Dict("type" => "chat-history", "thread" => thread, "messages" => r.messages, "more" => r.more,
                        "unread" => Dict("project" => chat_unread(kb, p.caller, key, ""), "notebook" => chat_unread(kb, p.caller, key, doc))))
        elseif kind == "chat-delete"
            id = get(m, "id", 0)
            delete_message!(kb, p.caller, id isa Integer ? id : 0)
        elseif kind == "chat-seen"
            id = get(m, "id", 0)
            chat_seen!(kb, p.caller, p.project, thread, id isa Integer ? id : 0)
        end
    catch e
        e isa ErrorException || e isa Refusal || rethrow()
        answer(Dict("type" => "chat-error", "error" => e isa Refusal ? e.msg : e.msg))
    end
    return nothing
end

# ── Tools for agents ─────────────────────────────────────────────────────────────────────────────

"A notebook's thread, by its name in a hosted project (as `notebooks` lists it) or its document id."
function tool_chat_thread(key::AbstractString, notebook::AbstractString)
    n = String(strip(notebook))
    isempty(n) && return ""
    occursin(COLLAB_DOCUMENT, n) && !endswith(n, ".jl") && return n
    s = hosted_slate(kb())
    if s !== nothing && s.containers !== nothing && key in s.projects
        id = _notebook_docid(joinpath(hub_box(s.containers, key), "notebooks", key, n))
        isempty(id) || return id
    end
    error("No notebook $n in $key: name a hosted notebook as `notebooks` lists it, or a notebook by its document id")
end

"""
    project_chat(project::String; notebook::String="", before::Int=0) -> String

Read project `project`'s chat: its own thread, or with `notebook` that notebook's thread (a hosted
notebook as `notebooks` lists it, or any notebook by its document id). The latest messages, oldest
first, each with its id; `before` (a message id) reads further back. Without either, also lists the
notebooks' threads.
"""
function project_chat(project::String; notebook::String = "", before::Int = 0)::String
    refusing() do
        c = tool_caller()
        key = need_project!(kb(), c, project, VIEW)
        th = tool_chat_thread(key, notebook)
        r = chat_messages(kb(), c, key, th; before)
        lines = String[]
        for m in r.messages
            push!(lines, "[$(m["id"])] $(m["author"]), $(replace(first(m["sent_at"], 16), "T" => " "))" *
                         (isempty(m["cell"]) ? "" : " (on cell $(m["cell"]))") * ": " * (m["deleted"] ? "(deleted)" : m["text"]))
        end
        head = isempty(th) ? "$(key)'s chat" : "The chat on notebook $th of $key"
        out = isempty(lines) ? "$head has no messages yet." : head * (r.more ? " (earlier messages: before=$(r.messages[1]["id"]))" : "") * ":\n" * join(lines, "\n")
        if isempty(th) && before == 0
            others = [t for t in chat_threads(kb(), c, key) if !isempty(t["thread"])]
            isempty(others) || (out *= "\n\nNotebooks' threads:\n" * join(("- $(t["thread"])" * (isempty(t["title"]) ? "" : ": $(t["title"])") *
                                                                          " ($(t["messages"]) messages)" for t in others), "\n"))
        end
        out
    end
end
tool!("project_chat", project_chat; need = "tasks.view")

"""
    project_say(project::String, text::String; notebook::String="", cell::String="") -> String

Post `text` to project `project`'s chat, as the agent working for its person: to the project's own
thread, or with `notebook` to that notebook's (see `project_chat`), pointing at cell `cell` of it. The
people with the project's page or the notebook open see it at once.
"""
function project_say(project::String, text::String; notebook::String = "", cell::String = "")::String
    refusing() do
        c = tool_caller()
        key = need_project!(kb(), c, project, CONTRIBUTE)
        m = post_message!(kb(), c, key, tool_chat_thread(key, notebook), text; cell, agent = tool_actor().name)
        "Posted as message $(m["id"])."
    end
end
tool!("project_say", project_say; need = "tasks.edit")
