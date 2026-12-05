function recommendation_selection(values)
    liked, avoided = String[], String[]
    for v in values
        negative = startswith(v, "-")
        seed = recommendation_seed(negative ? chop(v; head = 1, tail = 0) : v)
        push!(negative ? avoided : liked, seed)
    end
    isempty(liked) && !isempty(avoided) && error("Enter at least one positive example")
    isdisjoint(liked, avoided) || error("An example cannot be both preferred and avoided")
    return [unique(liked); "-" .* unique(avoided)]
end

function personal_recommendations(c, selection, cancelled; post = s2_recommendations)
    (isempty(selection) || cancelled()) && return []
    seeds = (; positive = [s for s in selection if !startswith(s, "-")],
               negative = [s[2:end] for s in selection if startswith(s, "-")])
    result = post(seeds; key = resolve_key(c.semantic_scholar_key, "semantic_scholar_key"), limit = 10)
    papers = result["recommendedPapers"]
    papers isa AbstractVector || error("Unexpected Semantic Scholar response")
    items = []
    for paper in Iterators.take(papers, 10)
        cancelled() && break
        paper isa AbstractDict || continue
        id = something(answer_text(get(paper, "paperId", nothing)), "")
        occursin(r"^[A-Fa-f0-9]{40}$", id) || continue
        ref = s2_reference(paper)
        isempty(strip(ref.title)) && continue
        url = "https://www.semanticscholar.org/paper/$(lowercase(id))"
        date = tryparse(Date, something(answer_text(get(paper, "publicationDate", nothing)), ""))
        push!(items, reading_item(lowercase(id), ref.title, ref.authors, date,
                                  something(answer_text(get(paper, "abstract", nothing)), ""), url; ref.doi, ref.arxiv))
    end
    return unique(i -> i.key, items)
end

personal_reading_source!("s2-recommendations"; label = "Recommended by Semantic Scholar",
    about = "research suggested from a person's own examples", normalize = recommendation_selection, fetch = personal_recommendations)
