"""
A research group's knowledge base: papers and where they were discussed, parsed from PDF into
sections and passages, embedded in several layers (models × granularities) and searchable by keyword
and meaning, with summaries, findings, studies, a tutor, and projects whose tasks people and agents
work on. Runs as the `zemi` Kaimon extension and as a shared service.
"""
module Zemi

using Base64
using CodecZlib
using CodecZstd: ZstdCompressor, ZstdDecompressor, ZstdCompressorStream, ZstdDecompressorStream
using Dates
using LinearAlgebra: dot, norm, qr, svd
import Random
using SHA
import Tar
using PrecompileTools: @setup_workload, @compile_workload
import TSne
using Sockets
using TOML
using UUIDs

using Colors: Colors, Color, Oklab, RGB, RGBA, TransparentColor, N0f8, red, green, blue, alpha
using DBInterface
using EzXML
using HTTP
using JSON
using PNGFiles
import libwebp_jll
import MuPDF_jll
using OpenSSL_jll: libcrypto
using SQLite
using Tables
import TimeZones
import KaimonGate
import YAML

include("locked_dict.jl")
include("refusal.jl")
include("http.jl")
include("times.jl")
include("identifiers.jl")
include("kinds.jl")
include("qdrant.jl")

include("config.jl")
include("store.jl")
include("schema.jl")
include("accounts.jl")
include("tasks.jl")
include("questions.jl")
include("webpush.jl")
include("projects.jl")
include("milestones.jl")
include("auth.jl")
include("literature_sources/arxiv.jl")
include("pdf.jl")
include("chunking.jl")
include("embeddings.jl")
include("vectors.jl")
include("code.jl")
include("repos.jl")
include("project_codebases.jl")
include("literature_sources/common.jl")
include("literature_sources/openalex.jl")
include("literature_sources/semanticscholar.jl")
include("fetched_references.jl")
include("ingest_history.jl")
include("ingest.jl")
include("dropped.jl")
include("search.jl")
include("summaries.jl")
include("kaimon_link.jl")
include("agents.jl")
include("evaluation.jl")
include("design.jl")
include("baseset.jl")
include("manage.jl")
include("sync.jl")
include("stores.jl")
include("s3.jl")
include("dataset.jl")
include("content_sync.jl")
include("access.jl")
include("capabilities.jl")
include("communities.jl")
include("landscape.jl")
include("bibliography.jl")
include("bibtex.jl")
include("authors.jl")
include("study.jl")
include("jobs.jl")
include("backup.jl")
include("backup_offsite.jl")
include("backup_vectors.jl")
include("records.jl")
include("resources.jl")
include("tools.jl")
include("task_tools.jl")
include("finding_tools.jl")
include("references.jl")
include("missing.jl")
include("watch.jl")
include("figures.jl")
include("daily.jl")
include("themes.jl")
include("page_images.jl")
include("notebooks.jl")
include("chat.jl")
include("processes.jl")
include("links.jl")
include("site_build.jl")
include("vitepress.jl")
include("obsidian_plugin.jl")
include("site_refresh.jl")
include("site_files.jl")
include("sign_in.jl")
include("about.jl")
include("service.jl")
include("local_key.jl")
include("site_packs.jl")
include("site_publish.jl")
include("dev.jl")
include("routes.jl")
include("admin.jl")
include("setup.jl")
include("model_choice.jl")
include("branding.jl")
include("escape.jl")
include("literature_sources/arxiv_categories.jl")
include("site.jl")
include("site_code.jl")
include("api.jl")
include("at_references.jl")
include("task_search.jl")
include("task_vectors.jl")
include("task_review.jl")
include("task_commits.jl")
include("media.jl")
include("project_access.jl")
include("document_access.jl")
include("library_store.jl")
include("site_records.jl")
include("agent_activity.jl")
include("people_activity.jl")
include("collab.jl")
include("hosted_slate.jl")
include("hosted_containers.jl")
include("hosted_kube.jl")
include("notebook_store.jl")
include("notebook_tools.jl")
include("hosted_agents.jl")
include("working_now.jl")
include("sources.jl")
include("project_chat.jl")
include("upload_source.jl")
include("zotero.jl")
include("zotero_links.jl")
include("obsidian.jl")
include("library_reading.jl")
include("library_bibtex.jl")
include("literature_sources/feed_fetch.jl")
include("literature_sources/personal_feeds.jl")
include("personal_discovery.jl")
include("sharing.jl")
include("connect.jl")
include("connect_service.jl")
include("connect_app.jl")
include("plugins.jl")
include("findings.jl")
include("finding_search.jl")
include("finding_comments.jl")
include("library.jl")
include("dataset_live.jl")
include("project_map.jl")
include("task_api.jl")
include("explore.jl")
include("explore_sets.jl")
include("notify.jl")
include("mcp.jl")
include("confine.jl")
include("activity.jl")
include("oauth.jl")
include("terminal.jl")
include("cli.jl")
include("hosted.jl")
include("main.jl")

export Config, Layer, KB, load_config, open_kb, default_kb
export parse_arxiv_id, parse_pdf, chunk_paper
export add_papers!, add_pdf!, refresh_metadata!, fetch_pdf!, parse_paper!, embed_paper!, ingest!, remove_paper!, drop!, restore!
export drop_layer!, build_layer!, search, rankings, compare_rankings, similar_papers, PaperHit, Passage
export mentions, export_base_set, seed!
export Record, RecordSection, RecordFigure, RecordSegment, put_record!, delete_record!, purge_source!
export record_source!, PLUGIN_API, SourceRun
export add_codebase!, list_documents, reindex!, resummarize!, classify!, classification
export SyncTask, sync_plan, sync!, embed_records!
export FocusArea, landscape!, read_landscape
export Reference, split_references, paper_references, CitedWork, cited_works, find_on_arxiv!
export watch!, watched, start_watch, judge_watched!, pick_daily!, feature_daily!, start_daily, dailies
export make_notebook!, start_notebook, add_notebook!, paper_notebooks
export ask_chat!, chats, chat_messages
export Study, Theme, Synthesis, load_study, study_evidence, theme_overlaps, crossings, theme_timeline,
       find_candidates, add_candidates!, draft_theme!, draft_synthesis!, draft_study!, draft_markdown, search_arxiv,
       StudyMarkdown, study_text, papers_table, overlaps_table, crossings_table, write_study_bib
export cite_key, bib_entry, bibliography
export author_key, authors
export DatasetConfig, DirStore, S3Store, dataset_store, publish!, pull!, new_publish, follow_dataset!, issue_key, list_keys, revoke_key
export Summarizer, summarize_paper!, summaries, import_summaries!
export ProbeQuestion, probe_questions, evaluate_rankings, probe_rankings, score_ranking, fuse, judge_summaries
export DesignData, LayerCost, SummaryCost, measure_design_data, design_point
export create_tools, shutdown
export write_site, site_paper, related_papers
export project_map, read_project_map, remote_project_map, ProjectMap, Thread, threads, thread_state,
       glance_markdown, summary_markdown, activity_by_day, thread_tasks, finished, finished_markdown, done_at


# The zemi app's entry, compiled into the package image so that a command starts at once rather than
# compiling the commands it may run first.
precompile(main, (Vector{String},))

# The maps' layouts, run once on a little random data, so the first map made after a start does not wait
# on compiling them: t-SNE exactly and by Barnes-Hut, the randomized SVD they start from, UMAP and
# PaCMAP, in two and three dimensions. A few steps each is enough to compile every method they call.
@setup_workload begin
    rng = Random.MersenneTwister(1)
    few = unit_columns(randn(rng, 16, 40))
    many = unit_columns(randn(rng, 460, 460))
    @compile_workload begin
        for X in (few, many), dims in (2, 3)
            tsne(X; dims, iterations = 3)
        end
        for dims in (2, 3)
            umap(few; dims, epochs = 3)
            pacmap(few; dims, iterations = 3)
        end
    end
end

end # module Zemi
