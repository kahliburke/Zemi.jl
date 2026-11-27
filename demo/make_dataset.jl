# Make the demo dataset: read the demo's papers with its config's models, build the landscape and
# a paper of the day, and publish them to a directory store. Run once by a maintainer, with Ollama,
# Qdrant and Kaimon (whose agents summarize) at hand:
#
#     julia --project=app demo/make_dataset.jl [store] [--keep-summaries]
#
# With --keep-summaries, papers read before keep their summaries and the layers built on them, rather
# than being summarized again when the prompts have changed: each summary takes an agent reading the
# paper whole. Only what reads their text, and the recorded papers, are brought up to date.
#
# The store (by default ~/.local/share/zemi/demo/dataset) is what the demo's other scripts import.

include("demo.jl")
using Zemi
import Kaimon               # the agents that summarize
const K = Zemi

args = filter(a -> !startswith(a, "--"), ARGS)
store = abspath(expanduser(get(args, 1, DEMO_DATASET)))
keep = "--keep-summaries" in ARGS
work = joinpath(DEMO_CACHE, "make")
ENV["ZEMI_CONFIG"] = demo_config(work; prefix = "zemi_demo_make",
                                 dataset = Dict("role" => "publish", "stream" => "demo", "store" => "dir:$store"))
kb = K.kb()
say(msg) = @info msg
K.agent_session()

K.ensure_qdrant(kb.config) || error("Qdrant is not answering at $(K.Qdrant.url())")
layers = keep ? filter(l -> isempty(l.source), K.ingest_layers(kb.config)) : K.ingest_layers(kb.config)
failed = filter(r -> !r.ok, K.ingest!(kb, PAPERS; layers, classify = !keep, progress = say))
isempty(failed) || error("Reading failed: " * join(("$(r.id): $(r.error)" for r in failed), "; "))

# The papers recorded but not read: their arXiv records, abstracts embedded, reference lists fetched.
K.add_papers!(kb, RECORDED)
K.refresh_metadata!(kb, RECORDED)
K.embed_records!(kb, RECORDED; progress = say)
say(K.references_report(K.fetch_references!(kb, [PAPERS; RECORDED]; progress = say)))

# Figures cut from each reading, as WebP: the service's figure sweep, which this script runs itself.
K.cut_papers_figures!(kb; progress = say)
K.webp_figures!(kb; progress = say)

K.landscape!(kb; progress = say)

# The paper of the day, analysed once: a dataset made again keeps the analysis it has.
if ismissing(K.scalar(kb, "SELECT day FROM daily WHERE doc_id = ? AND status = 'done'", (DAILY,)))
    day = K.utc_today()
    K.execute!(kb, "INSERT OR REPLACE INTO daily (day, doc_id, source, why, status, picked_at) VALUES (?, ?, 'library', ?, 'picked', ?)",
               (day, DAILY, "How millimetre-scale texture decides where larvae settle bears on every restoration design the group is weighing.",
                K.now_iso()))
    K.feature_daily!(kb, day, DAILY; progress = say)
end

r = K.publish!(kb; progress = say)
@info "Published the demo dataset to $store" r
