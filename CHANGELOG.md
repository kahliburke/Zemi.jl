# Changelog

## 0.7.2

### Fixed

- The site builds when a paper's reference list holds a long run of digits, such as an ISBN.

## 0.7.1

### Fixed

- Fetching a codebase's repository no longer leaves a git process behind each time. Git 2.47 and
  later start maintenance detached after every fetch; where the service is a container's first
  process nothing reaped them. Zemi's git keeps maintenance in the foreground, and the image runs
  `tini` as its first process.

### Changed

- A clone already up to date with its repository is not fetched: one `git ls-remote` asks.
- `[shared] github_webhook_secret` turns on `/hooks/github`, where GitHub reports a repository's
  pushes, from the GitHub App's webhook or the repository's; the codebases read from it are fetched
  and their commits read at once. `[shared] fetch_every` sets the seconds between fetches of all the
  clones: 60 by default, 900 with a webhook secret.

## 0.7.0

### Breaking

- The database moves from schema 40 to 42 on first start, keeping a snapshot first
  (`data.backups/kept/before-schema-42`); 0.6 cannot read it afterwards.
- The notebook tools for hosted projects are the hub's own: `notebook_read`, `notebook_add_cell` and
  the rest are replaced by Slate's tools as the hub describes them, `slate_read`, `slate_add_cell`, …,
  each taking the project. Agents also get `slate_eval`, `slate_check_eval`, `slate_pkg`,
  `slate_set_bind`, `slate_diag` and `slate_api`. Needs a hub with Kaimon Slate's tool catalog.

### Changes

- Shared services can give another Zemi instance read access to a project's kept files over
  HTTPS. `zemi verify-project-files` compares the names and original bytes on both instances.

- **Tools a notebook offers**: a function a hosted project's notebook declares with `@agent_tool` is
  served as `<project>_<name>`, run in its notebook on the project's server, to the people who reach
  the project as far as it asks (`access = :view`, or contributors by default), over `/mcp` and to
  the project's Agent panel. The hubs' catalogs are kept, so the tools are served while a hub sleeps.
- Requires Kaimon 2.18.
- **What a project researches**: a project has focus areas of its own, and each paper read is rated
  for each project against its focus areas, description, active milestone and the library papers
  nearest it. Papers rated related or central go into the project's library at once; one taken out
  is not put back. The arXiv watch rates new papers for the projects, and takes in one central to a
  project. Papers can be added on the site straight into a project's library.
- What an agent puts in a project's library is in it at once, as a person's is, and the proposals
  waiting are kept. A person takes out what does not belong; the judge does not put it back.

### Fixes

- An OpenCode agent reads and writes the files in its own folder, so it summarizes papers and
  tutors (Kaimon 2.18). This includes GitHub Copilot's models, with OpenCode signed in to a paid
  Copilot plan.
- Trying a model that times out names the timeout it hit.
- An MCP client that registers addresses elsewhere beside one on this machine, as VS Code does, is
  registered with the ones on this machine, and signs in on whichever port it listens on.
- A paper read outside a job (a PDF added by an agent, a paper read for the tutor, the paper of the
  day or a notebook) has its page on the site served once it is read.

## 0.6.1 (2026-12-04)

- **Vault notes**: notes read from a person's Obsidian vault before they had an account are private
  to them, as notes read since are. A note's Open in Obsidian button is shown to its person alone.

## 0.6.0 (2026-12-02)

### Breaking

- The database moves from schema 22 to 39 on first start, keeping a snapshot first
  (`data.backups/kept/before-schema-39`); 0.5 cannot read it afterwards.
- The shared knowledge base is exported as `default_kb()`; `kb` is no longer exported, so code and
  notebooks can name their own knowledge base `kb`.
- `[landscape] clusters`, a fixed number of clusters, is replaced by `[landscape] resolution`
  (default 1.0): the landscape's clusters are now found as communities, their number the library's own.

### Changes

- **Whoever runs a knowledge base for themselves has an account**, made from git's name and email
  the first time it is run: an admin and a maintainer of every project, whom agents can ask and work
  can be given to. What they were given by name, and their library, are theirs by account.
- **Reference lists for papers not read in full**, from Semantic Scholar (OpenAlex for a work it does
  not know): fetched when papers are recorded, or for those already here with **Fetch references** or
  `zemi references`, with nothing summarized or embedded again. Their citations show on the paper's
  page, in **Cited by**, on the explore page and in the missing works. Schema 33 keeps them.
- **Explore on a static copy**: the site is built with the explore page's map, of the documents open
  to anyone, and each document's card and nearest, so the demo and other static copies can explore
  without the service. Search there matches titles; mapping a part by itself needs the service.
- **Clusters by Leiden**: the landscape's clusters, and those a map of a part finds for itself, are
  the communities of the graph joining each document to its nearest in meaning, rather than k-means.
  They follow the map's regions more closely, and keep their papers and names as the library changes.
  The landscape is rebuilt once, and its clusters named afresh.

- **A project has several codebases**, the first its main one, linked one by one or chosen from a
  GitHub organization's repositories, which are listed again each day for new ones. Schema 32 moves each project's
  codebase into the new table. `update_project!` no longer links codebases: `project_codebase!` does.
- Share the current page as a link or with editable text from the site navigation.

- **Signing in to a knowledge base run for one person**: an OAuth client, such as a Slate notebook
  citing from its bibliography, signs in with the owner's consent and reads what the owner sees.
  Configuration lists the clients connected and revokes them. A group's site signs a client in to a
  member's account as before.
- **Citation keys** for records and uploads are short and readable (`water-levels`,
  `rowan2024-soil`), given once and kept; arXiv papers keep `arXiv:<id>`.
- **Other agents**: Codex, Gemini and OpenCode can read papers, summarize codebases, tutor and make
  notebooks, offered on setup and Configuration once installed here. They read the extracted text.
  A shared service runs only Claude and OpenCode agents, whose tools Kaimon holds to their folder.
- **The first admin of a shared service** is named on the server: `zemi admin EMAIL`, or
  `install.sh --admin EMAIL`. The service refuses to start when nobody could administer it.
- **`zemi connect`** finds the knowledge base run on this machine wherever it is served, the
  development site included, and follows it when it moves. `zemi connect --background` for it has
  the knowledge base sync the folders itself whenever it runs, with no login service.
  `zemi connect --status` says where the folders go, what syncs them and whether it is syncing now.
- **Bibliographies**: a `.bib` file in one's library (BibTeX or BibLaTeX, from JabRef or Zotero) is
  read entry by entry, each as the PDF it links, its arXiv paper, the paper its DOI has a copy of,
  or a resource. Its keys cite those documents in the person's notes, notebooks and `/api/bib`.
- **Your library** has a page of its own, first in the top bar's menu, run for one person too: its
  folders, each `.bib` file with the entries whose PDFs are missing, and the machines syncing it.
- **Explore**: every document one may see placed by meaning, on a map or in a 3D space to fly
  through, with the links people made between them (citations, references, evidence, task links)
  and the pairs most alike that no link joins yet, to link as related or set aside. A cluster, a
  project's library, a search or a drift can be mapped by itself, its clusters found again at a
  finer grain. A paper's or record's page shows its neighbourhood.
- **The Obsidian plugin** (`zemi obsidian VAULT` installs it) puts the knowledge base beside one's
  notes: a pane with a paper note's summary and figures and the documents nearest the note, search
  to insert a citation, and paper notes added by arXiv id or DOI. A note's citations link to what
  they cite, with the document shown on hover, and `zemi` blocks in a note show a search, the note's
  references, or a project's tasks or findings. A note's page in Zemi opens it in Obsidian. One
  sign-in can ask for several scopes, and the sign-in pages follow the theme of the app asking.
- **Codebases** a project adds are read at once; one not read yet says so rather than showing no
  files.
- **Search** shows references as links in results and on a record's page, and the recently posted
  list follows the kind of document the search is set to. Findings come after the documents found,
  and are a kind of their own to search alone. A query of three words or more that a few documents
  hold word for word puts them first. A summary layer counts with the layer of its text as one
  ranking, so notes and codebases, which are not summarized, rank alongside papers.
- Edited task notes show when they were last changed on the board and in the `task` tool.
  The `task` and `media` tools also show when an attachment was first uploaded.
- **The board** keeps a dragged subtask under its task unless it is dropped onto another;
  "make it a task of its own" on its page takes it out.
- **The installers** have Kaimon set itself up (`kaimon --setup-defaults`) where it can.
- **Backups off the machine**: `[backup.offsite]` copies the latest snapshot daily to a bucket or
  a mounted drive, each file once, sealed with a key the server holds (`zemi backup --offsite-key`)
  and a recovery passphrase (`zemi backup --offsite-recovery`), either of which opens it. `zemi backups
  --offsite --check` proves in seconds that the latest copy restores (`--full` fetches every file),
  `zemi restore --offsite COPY` restores one, and the Status page shows how far a copy has got.
- **The vectors are snapshotted daily** beside the backups (`[backup] vectors_every_hours`,
  `vectors_keep`), and `zemi restore --vectors` puts them back, so a restored machine searches again
  without embedding everything anew.
- **`zemi export FOLDER`** writes documents, with the links between them and a project's findings
  (`--findings`), as a dataset for tools outside Zemi, without touching the knowledge base. A published
  stream now carries the document links too.
- **Add papers by DOI**: its arXiv copy or open PDF is read in full, and a closed paper is kept as a
  resource with its citation and abstract until a copy can be read.
- **Search** runs from the header on every page, with a command palette and editor shortcuts. It
  finds task notes too, and a search's results can be shared as a link.
- **Stable addresses**: the knowledge base's pages are at `/kb/…` and notebooks' at `/notebooks/…`;
  links to their former addresses, as notes and notifications keep them, are sent on.
- **A summary says how it was made**: who wrote it, what it read, and the tokens it took, with an
  agent's cache reads and writes counted apart. Schema 39 keeps them.
- **Ingestion history** is kept per document, with a retry for those that failed, for
  `[ingestion] history_days` (90 by default).
- **An About page** says who runs a shared knowledge base, where, and with which models.
- **The site installs as an app**, and the public demo reads offline. `[shared] offer_notifications
  = false` keeps a site from offering notifications by itself.
- **Section headings in PDFs**: a heading set in another typeface at the body's size or in a subset
  bold face, numbered with a bar or colon (`1 | Introduction`), or opening a larger block of text is
  found, and more named headings are known. Papers are read again once; only passages whose text
  changed are embedded again.
- **A project's chat**, beside its board, with a thread for each notebook; unread messages show on
  Working now. Agents read and post with `project_chat` and `project_say`, and a thread or chosen
  messages can be kept as a record of the project.
- **Vectors Qdrant lost come back at the service's start**: layers whose collections are gone or
  empty are restored from the latest vectors' snapshot, and what was embedded after it is embedded
  again. Tasks' and findings' collections holding fewer points than recorded are made again whole.
- The Status page and `/api/status` name the knowledge base and the Zemi version.
- Administration shows the running Zemi version and its source commit. A container build stamps
  the commit with the `ZEMI_BUILD_REVISION` build argument.
- Admins see when each person was last active, on the web or by token.
- The explore page's co-publications tell authors apart by ORCID.
- Reads of a slow PDF, arXiv or Zotero give up when the connection goes quiet.

### Writing notebooks together (experimental)

Off unless `[slate] shared` is set. Until Kaimon Slate 2.5 is released, it needs Kaimon Slate from its
`cowrite-trial` branch; running a cell on another person's machine needs KaimonGate 1.9.

- **Rooms**: the people writing a Slate notebook together meet in its room, kept by the knowledge base
  for the notebook's project. Their hubs connect directly, through the knowledge base when they cannot,
  and the knowledge base vouches for the CURVE keys of the hubs of the project's contributors. A
  notebook can be shared with chosen people of its project. Losing access to the project ends a
  person's connections at once.
- **Working now**: a page, a strip on the project's board and a count in the top bar show who is
  working on which notebook, as each person chooses on their account (not seen, seen, or with an
  outline and figure) and as each notebook allows. A visitor asks to join, or drops in, and opens the
  notebook in their own hub or on the group's server.
- **Hosted hubs** (`[slate.hosted]`): a Slate hub for each hosted project, at a host of its own,
  entered by the project's contributors through the knowledge base's sign-in. With
  `[slate.hosted.containers]` the knowledge base runs each in a container of its own, limited and
  started when someone comes to its notebooks, stopped when idle. A project can have apps beside its
  hub (`[slate.hosted.apps]`).
- **Hosted hubs on Kubernetes** (`[slate.hosted.containers.kubernetes]`): each project's hub runs
  as a pod in a namespace, scaled to none when idle, on a volume the knowledge base also mounts.
  A hub is sized by a request and a ceiling, and `[slate.hosted.containers.projects.<KEY>]` gives a
  project its own.
- **A project's Notebooks page** lists the notebooks being worked on and those kept on its hub, each
  with its history: the knowledge base keeps every version of a hosted project's notebooks in its
  content (`projects/<KEY>/notebooks/`, which content sync and the site leave out), with who worked on
  it, the change each made, and Restore. Schema 37 keeps the revisions.
- **Agents in a hosted project's notebooks**: `notebooks`, `notebook_read`, `notebook_add_cell`,
  `notebook_edit_cell`, `notebook_run`, `notebook_view`, `notebook_inspect`, `notebook_rename_cell`
  and `notebook_delete_cell`, over `/mcp` and to Kaimon's agents, for those who contribute to the
  project. The knowledge base starts a sleeping hub and passes the call to it, where Slate's own tools
  run it: cells run on the project's server, and people with the notebook open see the changes.
  The cells an agent adds are marked as added by it ("Claude for …").
- **The Agent panel on a hosted hub**: the knowledge base runs the panel's agent in its own Kaimon,
  for the contributor who asked, with the notebook and reading tools only, and sends its events
  to the panel.

## 0.5.2 (2026-11-25)

- **Connecting claude.ai**: a client that asks for every scope the server lists, as claude.ai's
  connectors do, is given access to `/mcp`, which includes the library.

## 0.5.1 (2026-11-23)

- **Figures in series of their own**: captions such as "Fig. S2", "Supplementary Figure 1",
  "Table A1" and a report's drawings, maps and plates ("Annex, sheet S1") are read as captions, and
  their figures are cut and listed after the paper's own. A figure on a page of another size than
  the paper's text, such as a drawing on a landscape page, is cut from that page's own edges.
  Papers are read again (parser version 6) on the next sync.
- **MuPDF comes with Zemi** (MuPDF_jll), so nothing else needs installing to read papers, and the
  installers no longer install it. The `mutool` setting is empty for that one; a program named there
  is used instead.
- **Tables** whose row of column names is long enough to read as a sentence are cut whole.

## 0.5.0 (2026-11-21)

### Breaking

- The database moves from schema 20 to 22 on first start, keeping a snapshot first
  (`data.backups/kept/before-schema-22`); 0.4 cannot read it afterwards.

### Changes

- **Windows**: Zemi runs for one account without administrator rights. It builds and serves the
  site, reads codebases, recognizes and stops its own processes, and takes Windows paths (and a
  leading `~`) wherever it takes paths. `deploy/windows/install.bat` installs it with Julia, MuPDF,
  Ollama, Git, Claude Code and Kaimon, set up and connected.
- **One-step install on macOS and Linux**: `deploy/install-personal.sh` does the same for one
  account, through Homebrew on macOS, and on Linux through the system's packages where `sudo` is
  allowed, or into `~/.local`. Both installers pull `qwen3-embedding:4b` alone, and set Kaimon's
  code search to it.
- **The arXiv watch** places papers for a group without focus areas. When the group's description
  or focus areas change, the watched papers not yet taken in are placed and judged again. A
  cancelled watch stops between papers and leaves the rest to the next.
- **Papers without headings** are read as one section, Full text, rather than none; headings set in
  a medium, demi, heavy or black weight are recognized.
- **An agent's question to anyone** also reaches the person it works for, as on a knowledge base of
  one.
- **An agent taking a codebase task** is told how its commits name it (`Tasks: KB-12`, or
  `Fixes KB-12` in the one that finishes it), so they are recorded as the task's work.
- **Record pages** are served under `zemi dev`, and a private record's page says it is private.
- **A codebase whose files cannot be listed** shows what Git said.
- **The guide** starts with the site's Setup and Configuration pages, with screenshots.

## 0.4.0 (2026-11-14)

### Breaking

- The database moves from schema 14 to 20 on first start, keeping a snapshot first
  (`data.backups/kept/before-schema-20`); 0.3 cannot read it afterwards.
- `zemi connect` with no arguments opens the terminal app on a terminal, and prints a line for each
  change elsewhere, rather than syncing in the foreground silently; `--install` is now `--background`
  (the old name still works).

### Changes

- **Private libraries**: everyone signed in keeps their own notes and files in a space of their own
  in the site's library store (`[library]`, kept apart from the dataset), read for their searches and
  agents alone. A document can be private to the people who brought it in, whatever anyone's role.
- **Obsidian vaults** in a library are read as notes: records the person's searches and agents use,
  wikilinks references between them, and a note naming a paper by arXiv id or DOI brings the paper in.
  Paper notes get references back (`zemi`, `zemi-page`, and the paper's details where the note's
  template leaves them empty); nothing else is written into the vault. PDFs in a library are read as
  documents.
- **Sharing and contributing** what one holds, from the Documents page: shared, a document stays its
  holder's and live; contributed, the group gets a version that stays; removed from one's library,
  it goes once no one holds it. Project access applies to any kind of document.
- **`zemi connect`** keeps a folder (an Obsidian vault) in step with one's library, signed in through
  the browser for a token that reaches the library alone (OAuth scope `library`), or to the knowledge
  base on the same machine. `zemi connect` alone opens a terminal app that shows the folders, what
  moves, and adds, removes and pauses them; `--background` syncs from every login (`--status`,
  `--stop`). The account page shows the library's folders and the machines keeping them in step,
  each signed out there.
- **Zotero groups are linked from a project's library**, by its maintainers: a group's address, and
  an API key for a private one, checked with Zotero and kept where the service alone reads it. Each
  group shows its items, when it was last read and any error; one group failing no longer stops the
  others. The Configuration page lists the groups and sets whether items are sorted first.
- **Cmd-K palette**: anywhere on the site, it finds the knowledge base's tasks, findings, papers,
  records, notebooks and code as one types, goes to any page or project, searches the knowledge base
  for the words, adds a paper by its arXiv id, DOI or address, syncs, and switches the theme. A static
  copy of the site keeps VitePress's search. The Search page takes its query from `?q=`.
- **Agents see what is attached**: `media` opens a file attached in a task, note or finding by its
  address (an image shown, a PDF's text and pages, a text file's text), to whoever may see it.
  `task`, `next_task` and `finding` show the newest images and list the other files.
- **Names follow renames**: notes, questions, activity, tasks, findings and their comments show each
  person by the name their account has now, agents' notes by the name of whom they work for, and a
  person's own notes stay theirs to edit after a rename. Mentions show the current name, in task
  titles and notifications as `@Name`.
- **Questions and answers open where they are**: from Waiting on you, Focus, what others did lately
  and notifications, a task opens scrolled to the note, marked for a moment (`#KB-12/345` links to one).
- **Removing a note**: a comment, progress note or question is removed by whoever may edit it (on
  the task's activity, or `task_note_remove` for an agent's own); the activity keeps that it was
  removed. A comment on a finding is removed by its writer.
- **Jobs show when they ran**: when each started and finished, how long it took and how many
  documents it changed; the Operations page also shows a job's result or error.
- **A project's codebase** can be linked by a folder's path, or a repository's address, from its board.
  A shared service reads a folder of its machine in place; only someone with `config.edit` adds one.
- **Sources** can remove a record whose item is gone (`Zemi.remove!`), follow one that moved
  (`Zemi.rekey!`), and have their records embedded for searching without summarizing them
  (`summarized = false`), and say what their records are (`about`), as agents are told.
- **`zemi` starts in about a second**: the app's entry is compiled into the package image.
- **Signing in a client** (`zemi connect`, an MCP client) shows pages in the site's colors, light or
  dark, and says when an approval was denied.
- **The Documents page** says what one's library is, and how to fill it while it is empty.

## 0.3.2 (2026-11-10)

- **Studies** link the codebases they find to the codebases' pages, and show without a link what
  the site has no page for; a bibliography entry names a page only where there is one.

## 0.3.1 (2026-11-10)

- **On a phone** an open task takes the whole screen, closed by a back arrow; the board's columns
  swipe one at a time, its views bar scrolls on its own, and the project's About and the filters
  fold away until asked for. Wide tables scroll in place rather than widening the page, and small
  buttons are a finger's size on a touch screen. Where a panel is docked, a tablet's, its edge
  drags by touch.
- **API tokens** are known by their hash alone, so those an earlier version issued under another
  prefix keep working.
- **Search** on a server whose Qdrant Kaimon runs: the shared service starts that Qdrant when it is
  not running, and keeps to it once the service's own Kaimon is up.

## 0.3.0 (2026-11-10)

- **Installing**: `pkg> app add Zemi` installs `zemi`, which no longer carries Kaimon: it reaches the
  Kaimon running on this machine for its agents and Qdrant.
- **In Kaimon**: Kaimon can run the knowledge base as its extension (`zemi kaimon` registers it),
  starting it with itself and serving it as `[service]` says: for one person or shared, built or
  for development. Its panel in Kaimon's Extensions tab shows how it is going and changes how it
  runs. Once Kaimon runs it, `zemi` says so instead of serving a second copy. `zemi manual` and
  rebuilding on Enter are gone.
- **The model that reads papers** is chosen by where it runs, with what each choice needs on this
  machine, tries on a section of a paper to compare, a choice among OpenCode Zen's models, and a local
  model pulled from the page (the disk's room checked first). The same choice is on the
  Configuration page, and the front page says when summaries keep failing.
- **A section** opens on the paper's own pages, where it starts, with the rest of the pages dimmed;
  in the dark theme they are recolored for it, or shown as printed. Its extracted text is a click
  away.
- **Papers** are read again on the next sync, so a display equation holds only its own lines and the
  math labels of a figure the reading puts after it go with the figure.
- **Focus** on a board shows only your part of the project: questions for you and answers to yours,
  your tasks, the plans and reviews that concern you, and your questions still waiting.

## 0.2.0 (2026-11-09)

- **Notifications**: what newly waits on a person (questions for them, answers to theirs, plans and
  work to review, tasks assigned to them) comes to their phone or computer through the browsers' Web
  Push, encrypted and signed by the service itself. Offered once in each browser; on an iPhone, from
  the site added to the Home Screen.
- **Questions** on a task are asked of the agents, a person or anyone, and answered with a reply. An
  agent's question asked back goes to the person it works for.
- **The board** sorts its columns, hints in colour at what concerns you, marks cards others changed,
  and searches with a spinner while it runs. Who may edit an agent's note: the person it works for,
  and the project's maintainers.
- **Resources**: data sets, portals, laws and works cited without a copy to read, with pages, types,
  citations and a list. A **Cite** button on papers, resources, records, findings and tasks.
- **Zotero**: a group's library kept in step, each item sorted by the summarizer as a paper, resource
  or codebase, and works that are one merged.
- **Documents** are dropped from one page, and kept out of every source.
- **The service** backs itself up on a schedule, runs in containers (with Qdrant, Ollama and Caddy),
  installs on Ubuntu 26.04, and answers requests side by side. A privacy page; people may change the
  name they are shown by.
- **The landscape** places papers by when they were published or when the group had them, and is
  rebuilt when its format changes.

## 0.1.0 (2026-11-05)

The first release.

- **Documents**: arXiv papers, PDFs, codebases and records of the group's own work, read, summarized
  section by section, and embedded in several layers. Hybrid keyword and semantic search.
- **The site**: paper pages, topics, a timeline, a landscape against the group's focus areas, an
  arXiv watch, and a daily paper with an analysis.
- **A tutor** per paper, pitched to the reader's background, and notebooks made from papers.
- **Findings** that cite their evidence, and **projects** whose task boards people and agents share.
  A board shows who else is on it, and a planning session can follow one person and draw on it.
- **Agents** use all of it through MCP or Kaimon.
- **Solo or shared**: one person on a laptop, or a signed-in group on a server with roles, API
  tokens and a bibliography per person, sharing what they read as datasets.
- **Plugins** add sources of records, which bring in the group's work from other tools.
