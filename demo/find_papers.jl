# The demo's recorded papers (RECORDED in demo.jl): arXiv searches near the demo group's field, each
# paper once, those the demo reads in full left out, and those of another field (`ELSEWHERE`). Prints the list as demo.jl holds it, each paper
# with the search that found it and its title, to be looked over and pasted in:
#
#     julia --project=app demo/find_papers.jl > recorded.jl
#
# arXiv asks for one search every three seconds; it is often busy, and is waited on.

include("demo.jl")
using Zemi
const K = Zemi

# Each search's arXiv query, and how many of its most relevant to keep.
const MARINE = "(abs:marine OR abs:ocean OR abs:sea OR abs:coastal OR abs:reef OR abs:reefs)"
const SEARCHES = [
    ("reefs", "(abs:\"coral reef\" OR abs:\"coral reefs\") ANDNOT (abs:optimization OR abs:algorithm)", 70),
    ("bleaching", "abs:coral AND abs:bleaching", 40),
    ("seagrass", "abs:seagrass OR abs:eelgrass OR abs:posidonia", 30),
    ("heatwaves", "abs:\"marine heatwave\" OR abs:\"marine heatwaves\"", 40),
    ("sst", "abs:\"sea surface temperature\" AND (abs:forecast OR abs:anomaly OR abs:anomalies)", 40),
    ("larvae", "abs:larval AND (abs:dispersal OR abs:settlement OR abs:recruitment) AND $MARINE", 30),
    ("tipping", "(abs:\"tipping point\" OR abs:\"regime shift\" OR abs:\"regime shifts\") AND (abs:ecosystem OR abs:ecological) AND $MARINE", 30),
    ("kelp", "(abs:kelp AND (abs:forest OR abs:forests OR abs:canopy OR abs:farm OR abs:farms)) OR abs:macroalgae", 25),
    ("acidification", "abs:\"ocean acidification\" AND (abs:coral OR abs:marine OR abs:ecosystem OR abs:calcifying)", 20),
    ("fisheries", "abs:fisheries AND (abs:model OR abs:stock)", 30),
    ("benthic", "abs:benthic AND (abs:image OR abs:imagery OR abs:segmentation OR abs:habitat)", 25),
    ("plankton", "abs:phytoplankton AND (abs:bloom OR abs:model)", 25),
    ("mangroves", "abs:mangrove AND (abs:forest OR abs:forests OR abs:coastal OR abs:carbon)", 15),
    ("protected", "abs:\"marine protected area\" OR abs:\"marine protected areas\"", 25),
    ("reef-fish", "abs:\"reef fish\" OR abs:\"reef fishes\" OR (abs:fish AND abs:coral)", 25),
    ("ocean-ml", "(abs:ocean OR abs:marine) AND abs:\"deep learning\" AND (abs:forecast OR abs:forecasting OR abs:prediction)", 30),
]
# Titles that tell a paper of another field the searches still find (a word shared, a name).
const ELSEWHERE = r"\b(zebrafish|connectom\w*|C\. elegans|blockchain\w*|DeFi|language models?|LLMs?|neurons?|cancer|traffic|Potts|Hessian|copper|phycocyanin|seabream|fire)\b"i

c = K.Config()
seen = Set(PAPERS)
found = Tuple{String,String,String}[]                 # (id, search, title)
for (name, query, n) in SEARCHES
    papers = K.search_arxiv(query, c; max_results = n, patience = 120)
    kept = 0
    for p in papers
        (p.doc_id in seen || occursin(ELSEWHERE, p.title)) && continue
        push!(seen, p.doc_id); push!(found, (p.doc_id, name, p.title)); kept += 1
    end
    @info "$name: $(length(papers)) found, $kept new"
    sleep(3.1)
end

println("const RECORDED = [")
for (id, name, title) in found
    t = replace(first(replace(title, r"\s+" => " "), 90), '"' => '\'')
    println("    \"$id\",", " "^max(1, 14 - length(id)), "# $(rpad(name, 13)) $t")
end
println("]")
