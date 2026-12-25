migration!(40, ["""CREATE TABLE personal_feeds (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    url TEXT NOT NULL, checked TEXT, failed INTEGER NOT NULL DEFAULT 0,
    UNIQUE (user_id, url))"""])

function feed_date(raw)
    iso = match(r"^\d{4}-\d\d-\d\d", raw)
    iso === nothing || return tryparse(Date, iso.match)
    rss = match(r"^(?:\w+,\s*)?(\d{1,2} \w{3} \d{4})", raw)
    return rss === nothing ? nothing : tryparse(Date, rss[1], dateformat"d u yyyy")
end

function feed_records(xml, base)
    ncodeunits(xml) <= FEED_BYTES && isvalid(xml) && !occursin('\0', xml) || error("Invalid or oversized feed")
    occursin(r"<!\s*(DOCTYPE|ENTITY)"i, xml) && error("Unsupported XML declaration in feed")
    root = EzXML.root(EzXML.parsexml(xml))
    kind = EzXML.nodename(root)
    kind in ("feed", "rss", "RDF") || error("Expected an Atom or RSS feed")
    atom = kind == "feed"
    nodes(n, path) = findall(path, n, NO_NAMESPACES)
    children(n, name) = nodes(n, "*[local-name()='$name']")
    field(n, name) = join((strip(EzXML.nodecontent(x)) for x in Iterators.take(children(n, name), 1)))
    entries = atom ? children(root, "entry") : nodes(root, "./*[local-name()='channel']/*[local-name()='item'] | ./*[local-name()='item']")
    result = []
    for e in entries
        title = field(e, "title")
        isempty(title) && continue
        guid = field(e, atom ? "id" : "guid")
        links = children(e, "link")
        hrefs = atom ? [l["href"] for l in links if haskey(l, "href") && (!haskey(l, "rel") || l["rel"] == "alternate")] :
                       [strip(EzXML.nodecontent(l)) for l in links]
        url = ""
        for href in [hrefs; occursin(r"^https?://"i, guid) ? [guid] : String[]]
            isempty(href) && continue
            resolved = try HTTP.URIs.resolvereference(HTTP.URI(base), HTTP.URI(href)) catch; continue end
            if resolved.scheme in ("https", "http") && !isempty(resolved.host) && isempty(resolved.userinfo) &&
                    !occursin(r"[\s\\\x00-\x1f]", string(resolved)) && length(string(resolved)) <= RECORD_LIMITS.url
                url = string(resolved)
                break
            end
        end
        doi = nothing
        for v in (field(e, "doi"), field(e, "identifier"), guid, url)
            doi = parse_doi(v)
            doi === nothing || break
        end
        if isempty(url) && doi !== nothing && ncodeunits(doi) + 16 <= RECORD_LIMITS.url
            url = "https://doi.org/$doi"
        end
        key = isempty(guid) ? url : guid
        isempty(key) && continue
        date = nothing
        for name in ("published", "pubDate", "date", "updated")
            date = feed_date(field(e, name))
            date === nothing || break
        end
        summary = field(e, atom ? "summary" : "description")
        isempty(summary) && (summary = field(e, atom ? "content" : "encoded"))
        summary = first(squash(replace(summary, r"<[^>]+>" => " ")), 12000)
        authors = [strip(EzXML.nodecontent(a)) for a in nodes(e,
            "*[local-name()='author']/*[local-name()='name'] | *[local-name()='author' and not(*)] | *[local-name()='creator']")]
        people = first([first(a, RECORD_LIMITS.name) for a in authors if !isempty(a)], RECORD_LIMITS.people)
        sections = ["Summary" => summary]
        doi === nothing || push!(sections, "DOI" => doi)
        push!(result, (; key, title = first(title, RECORD_LIMITS.title), date, people, sections, url))
        length(result) == 100 && break
    end
    return result
end

feed_holder(caller) = caller.user_id === nothing ? not_permitted("Sign in to follow feeds") : caller.user_id
personal_feeds(kb, uid) = [Dict("id" => f.id, "url" => f.url, "checked" => coalesce(f.checked, nothing), "failed" => f.failed == 1)
    for f in query(kb, "SELECT id, url, checked, failed FROM personal_feeds WHERE user_id = ? ORDER BY url", (uid,))]

function follow_feed!(kb, uid, value)
    url = feed_url(value)
    transaction(kb) do
        exists = !ismissing(scalar(kb, "SELECT id FROM personal_feeds WHERE user_id = ? AND url = ?", (uid, url)))
        exists && return
        scalar(kb, "SELECT count(*) FROM personal_feeds WHERE user_id = ?", (uid,)) < 32 || error("You can follow up to 32 feeds")
        execute!(kb, "INSERT INTO personal_feeds (user_id, url) VALUES (?, ?)", (uid, url))
    end
end

feed_lock(uid) = paper_lock("personal-feeds/$uid")
function unfollow_feed!(kb, uid, id)
    lock(feed_lock(uid)) do
        execute!(kb, "DELETE FROM personal_feeds WHERE user_id = ? AND id = ?", (uid, id))
    end
end

function poll_personal_feeds(run; fetch = fetch_personal_feed)
    kb = run.kb
    rows = query(kb, """SELECT f.* FROM personal_feeds f JOIN users u ON u.id = f.user_id WHERE u.disabled = 0
                        AND (f.checked IS NULL OR f.checked < ?) ORDER BY f.checked, f.id""", (iso_ago(Hour(1)),))
    for f in rows
        cancelled(run) && break
        "library" in user_permissions(kb, f.user_id) || continue
        items = try
            response = fetch(f.url)
            feed_records(response.xml, response.url)
        catch e
            e isa InterruptException && rethrow()
            execute!(kb, "UPDATE personal_feeds SET checked = ?, failed = 1 WHERE id = ?", (now_iso(), f.id))
            continue
        end
        child = SourceRun(kb, run.source, run.job; holder = f.user_id)
        try
            lock(feed_lock(f.user_id)) do
                ismissing(scalar(kb, "SELECT id FROM personal_feeds WHERE id = ?", (f.id,))) && return
                for item in items
                    cancelled(run) && return
                    run.added + run.changed + child.added + child.changed < run.source.budget.records ||
                        spend!(run, "record budget reached")
                    key = bytes2hex(sha256("$(f.user_id)\0$(f.url)\0$(item.key)"))
                    date = item.date
                    if date === nothing
                        old = scalar(kb, "SELECT happened FROM records WHERE source = 'feeds' AND key = ?", (key,))
                        date = coalesce(old, utc_today())
                    end
                    put!(child, merge(item, (; key, date)))
                end
                execute!(kb, "UPDATE personal_feeds SET checked = ?, failed = 0 WHERE id = ?", (now_iso(), f.id))
            end
        finally
            run.added += child.added
            run.changed += child.changed
            run.skipped += child.skipped
            run.dropped += child.dropped
            # A global source job can name records that already appear on the public site.
            for id in child.touched
                isequal(scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)), "open") && push!(run.touched, id)
            end
        end
    end
end

record_source!("feeds"; label = "From a personal reading feed", every = Minute(5), poll = poll_personal_feeds,
               configured = true, used = kb -> !ismissing(scalar(kb, "SELECT 1 FROM personal_feeds LIMIT 1")),
               summarized = false, about = "an article from a person's RSS or Atom feed", api = PLUGIN_API)

route!("POST", "/api/library/feeds"; need = "library") do c
    uid = feed_holder(c.caller)
    follow_feed!(c.kb, uid, String(get(json_body(c), "url", "")))
    personal_feeds(c.kb, uid)
end

route!("POST", "/api/library/feeds/:id/remove"; need = "library") do c
    uid = feed_holder(c.caller)
    unfollow_feed!(c.kb, uid, parse(Int, c[:id]))
    personal_feeds(c.kb, uid)
end
