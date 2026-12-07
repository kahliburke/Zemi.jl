# Projects, records and findings

!!! warning "Needs a server"
    Projects, records and findings need `zemi` or `zemi --shared`; a static copy cannot show them. The
    screenshots are of the demo served by `zemi --shared`.

## Projects

A project has a key, `RB`, and numbered tasks, `RB-1`. A task has a Markdown plan, subtasks, a
milestone, a priority, an assignee and notes (progress, comments, questions). The board groups tasks
by status: proposed, backlog, ready, in progress, review, done.

Each column is in the order its cards were dragged into, with those agents are working on first. The
board's **Sort** sorts every column instead by priority (ASAP first, in the order marked so), by when
the milestone is due, by assignee (yours first), by when tasks last changed, or newest first. Cards
ranked alike keep the dragged order. The browser keeps the choice. Sorted otherwise, dragging still
moves a card between columns or under another task; reordering by hand needs the dragged order.

A link such as `/projects#LAKE-2/25` opens note 25 of task `LAKE-2`. Notes in different
tasks can share a number. Use both the task reference and the number when referring to a note.

A subtask stays under its task wherever it is dragged, unless it is dropped onto another task, which
puts it under that one. **Make it a task of its own**, on the subtask's page, takes it out.

A card's colours hint at what concerns you: an amber edge and **your answer** where a question waits
on you, a purple edge and **answered** where your question has an answer, an edge in the board's
accent on your own tasks. A blue dot marks a task others changed (people, or agents, yours too):
filled for a change since you opened the board, hollow for one within the hours chosen beside the
board's sort (4 by default, kept by the browser). Pointing at the dot says who changed it, and when.

**Focus** shows only your part of the project, in one column: the project's About, questions for
you to answer, answers to yours, your tasks by where they stand, plans and reviews that concern you
(yours, or made by your agents), and your questions still waiting for an answer. The rest of what
waits in the project is counted at the end. The browser keeps it on for each project you turn it on
in. It suits someone new to a project, or anyone with a few tasks in a large one.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/board-light.png" alt="A project board">
  <img class="dark-only" src="./assets/screenshots/board-dark.png" alt="A project board">
</figure>
```

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/task-light.png" alt="A task with its plan, subtasks and notes">
  <img class="dark-only" src="./assets/screenshots/task-dark.png" alt="A task with its plan, subtasks and notes">
</figure>
```

A project's **review** shows what it finished and when, how long work took from start to done, how
much was sent back from review, what agents did, its milestones, and its history.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/review-light.png" alt="A project's review">
  <img class="dark-only" src="./assets/screenshots/review-dark.png" alt="A project's review">
</figure>
```

Agents use the same board through the task tools ([Agents and MCP](agents.md)):

1. An agent's plan arrives as a proposed task.
2. A person edits it if needed and approves it.
3. The agent takes it with `next_task`, reports in notes, and moves it to review.
4. Questions from agents wait on the task for a person's answer (see [Questions](#Questions)).

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/proposal-light.png" alt="An agent's plan waiting for approval">
  <img class="dark-only" src="./assets/screenshots/proposal-dark.png" alt="An agent's plan waiting for approval">
</figure>
```

### Questions

A question on a task is asked of one recipient: the agents, a member of the project, or anyone on
it. **Ask** in the task's comment box offers the task's assignee first, then the agents, the other
members and anyone. A question waits under **Waiting on you → to answer** for whoever it is asked of,
until they reply or someone marks it resolved.

- **Reply** on a question answers it, or asks a question back. A question asked back waits on whoever
  asked the first (for an agent's question, the person the agent works for), and the first waits on
  its answer meanwhile.
- A plain comment answers nothing. When a question waits on you, the comment box offers
  "Answers …'s question", ticked, so a comment can still be the answer.
- Replies sit under their question. Its tag says whom it waits on, or that it was answered or
  resolved.
- Answers to your questions, and to those agents asked for you, wait under **answered** until you
  write on the task again or mark them resolved.

An agent's question goes to the person it names, else to whoever asked the question it replies to,
else to the task's assignee, else to anyone. Agents see the questions asked of them before their
next task, each with its note number, and answer with `task_note(ref, text; kind="comment",
reply_to=note)`.

A note can be edited (the pencil beside it) by whoever wrote it, by the person an agent wrote it
for, and, for any agent's note, by the project's maintainers. Nobody edits another person's notes.
Each edit keeps the text it replaced, under the note's **edited** mark.

### Notifications

In the shared service, what newly waits on you can come to your phone or computer as a
notification. The site offers them once in each browser to each person signed in, unless
`[shared] offer_notifications = false`; they can be turned on later under **Notifications** on the
account page, once on each device. They come for:

- **to answer**: a question asked of you by name. A question to anyone stays on the board.
- **answered**: an answer to your question.
- **yours**: a task assigned to you.
- **to approve** and **to review**: plans and work that concern you. These are tasks you created,
  tasks planned for you by an agent, tasks assigned to you, and tasks an agent working for you worked on.

You choose which of these come. What you did yourself never comes. Nothing comes while you are looking
at a board (its window in front), since its Waiting on you shows it. Each comes within half a
minute; changes moments apart come together as one notification, and clicking it opens the task.

- **Android, and Chrome, Edge, Firefox or Safari on a computer:** **Turn on in this browser**.
- **iPhone or iPad:** add the site to the Home Screen (Share, then *Add to Home Screen*) and open it
  from there. Then turn them on.
- **Quiet hours:** a phone's or computer's Do Not Disturb or Focus applies to these notifications too.

The browser's push service (Google's, Mozilla's, Apple's or Microsoft's) delivers each notification,
encrypted so only that browser can read it. The service signs what it sends with a key of its own,
kept in the data folder as `push_key`.

A project's **library** holds the papers, notebooks and codebases it works from, each with why it
matters. An agent's addition is proposed until a person keeps it.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/library-light.png" alt="A project's library">
  <img class="dark-only" src="./assets/screenshots/library-dark.png" alt="A project's library">
</figure>
```

References with `@`: `@RB-12` (task), `@arXiv:2401.00001` (paper), `@RB-F3` (finding), `@doc-…`
(upload), `@rec-…` (record), `@code:path#name` (codebase), and `@[label](kind:target)` for any kind. In a task they
become the task's links; in a finding, its sources.

Each paper, resource, record, finding and task has a **Cite** button. It shows its `@` reference, its
address and a Markdown link, and for a document its citation (APA) and BibTeX entry, each to copy.
The icon beside it copies the reference.

### Working together

In the shared service, a board shows who else has it open, as initials in its header, and what people
did on its tasks lately. Each person chooses how much of themselves others see, in the people menu:

- **Hidden**: nothing.
- **Here** (the default): that they are on the board.
- **Planning**: also the task they have open, what they are writing on it, and what is in view, so
  others can **follow** them through a planning session instead of sharing a screen. A follower's
  board opens what they open and scrolls to what they look at.

Those in a session, whoever is planning and those following them, can point and draw for each other
with the **pen** (the toolbar in the window's corner, or `P`); what they draw fades in a moment.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/planning-light.png" alt="Following someone through a planning session, with the pen">
  <img class="dark-only" src="./assets/screenshots/planning-dark.png" alt="Following someone through a planning session, with the pen">
</figure>
```

A project's codebases are linked from the code line under its context: one the knowledge base has, or
another by its repository's address or a folder's path. A folder is read where it is, on the
machine the knowledge base runs on; in a shared service, only someone who may change its
configuration adds one, since its readers see what is read from it. The first linked is the
project's main codebase, the one `@code:path` refers to; the star makes another main. An agent
working in any of them finds the project.

Several repositories may be linked at once, apart by commas. A GitHub organization or account
(`github.com/<owner>`) is listed instead: its repositories become the project's candidates, and
**Choose** ticks those to link, beside any linked on their own. Only those linked are read. The
organization is listed again each day, its new repositories marked new; with **link new ones as
they appear** they are linked and read, without forks unless asked and never archived ones. A
repository unticked or unlinked is declined, and not linked again by itself. One archived since it
was linked stays, marked, and is not fetched again; one the organization no longer lists is marked,
not unlinked. With the GitHub App installed for the organization, its private repositories the App
may read are listed too. Where codebases are added to the knowledge base itself (the Codebases page),
an organization is listed and chosen from the same way, those chosen added in no project.

When a project has codebases, a commit in any of them naming a task is recorded on it: on a trailer line
(`Tasks: RB-12`, or `Task:`, `Refs:`) or after `Part of`, as its work; anywhere else, as a mention.
A new commit that says `Fixes`, `Closes`, `Resolves` or `Implements RB-12` also moves the task to
review, if it is in progress and has not moved since. The first reading of a repository only records.

A link to an attached `.md` file opens a reading view with the same Markdown formatting as a task
note. A YAML header can supply the title and date. Expand **Metadata** for its other fields, or use
**Download original Markdown** for the exact file, including the header. Files over 2 MiB are
available to download.

## Records

A record is the group's own record of its work, usually a meeting: a title, a date, the people in
it and its text, with screenshots in place and a transcript where its source has them. Records come
from sources: Markdown notes uploaded on a project's board, and plugins that
read another system, such as a tool that writes meetings up from their recordings (see
[Extensions](extensions.md)). Each record carries its source's label, saying how it was made. A record handed in again replaces its content and is read again; it
keeps its id, its projects and the findings that cite it.

A record is searched, read and cited like any document, and given to agents and the tutor, who are
told what it is: what people said, not what is established. Its summary says
what was discussed and decided, what is open, and who is to do what. It is never one of the papers:
it is not in the lists of papers, the landscape, the bibliography or the dataset.

Every record says how it was made and when, on its page, in search results and in what agents read.
A new record is seen only by those who manage documents, until one of them links it to a project on
its page or the Documents page; then the project's members see it. They may also open it to every
reader. Run for one person, every record is theirs. The Records page lists those the reader may see,
and a project's board its own. Records are never built into the site: the service shows their pages.

## Resources and Zotero

A resource is something the group uses or cites without reading it in full: a data set, a data
portal, a news report, a law, or a book or paper with no copy to read. It has a title, authors, a
date, its type, a link and a note, and is found by search, cited as `@res-…`, kept in project
libraries and listed on the Resources page. It is not summarized. In the bibliography (`zemi bib`)
it is the entry its type calls for: an article in its journal or newspaper, a book, a chapter, a
report of its institution, and anything else a `misc` naming where it appeared and when it was accessed.

A Zotero group's library is kept in step with a project's library by the Zotero source. A project's
maintainers link a group from the project's library: its address on zotero.org (or its number), and
for a private group an API key that may read it (from zotero.org/settings/keys). Zotero is asked
whether the group can be read so before it is linked; the key is kept in the config folder, in
`zotero-keys/`, readable by the service alone, and is not shown again. A group is linked to one
project, and is read as soon as it is linked. Unlinking it stops reading it; what it brought in
stays. The Configuration page lists every group read, and sets whether items are sorted first.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/zotero-light.png" alt="A project's library with its linked Zotero group">
  <img class="dark-only" src="./assets/screenshots/zotero-dark.png" alt="A project's library with its linked Zotero group">
</figure>
```

Those who run the server can name groups in the config file instead, with one key for all of them;
the site shows them as set there, and they are changed there:

```toml
[sources.zotero]
groups = { 6748949 = "RB" }       # a group's id, and the project whose library keeps its items ("" for none)
# key = "file:/srv/zemi/.config/zemi/zotero"   # an API key, for a group that is not public
# prescreen = false                # leave items to their Zotero types
```

Zotero's types are often wrong: a data set or a news story filed as a document, a data set as a
journal article. So the summarizer first sorts each new or changed item as a paper, a resource (and
of which type), a codebase, or nothing to bring in. An item it is unsure of comes in proposed in the
project's library, with its reason, for a person to keep or drop.

Each hour it reads the items changed since its last run. A work with a DOI comes in as a paper when
a copy can be read: its arXiv copy (which OpenAlex knows, or a search of arXiv by its title finds),
else an open PDF OpenAlex points to. A link to a repository on a code host becomes a codebase.
Everything else, and a paper with no copy to read, is a resource; upload its PDF to read it in full.
Items that are the same work (the same DOI, or the same title) come in once, and one dropped here is
not brought in again.

## Your library

Everyone signed in keeps a private library: their own notes and files, which the knowledge base reads
like any other document, for their searches and agents alone. Nobody else sees what is in it, whatever
their role, until its owner shares it. It is private as a private repository is: kept from the other
members, not hidden from those who run the service.

A library is read by what is in it: [PDFs](#PDFs) as documents, [Obsidian vaults](#Obsidian-vaults)
as notes, and [bibliographies](#Bibliographies) (`.bib` files) entry by entry, each entry as the
document it names.

### Syncing a folder

`zemi connect` keeps a folder on your machine in step with your library: an Obsidian vault, a
reference manager's folder, or any folder of PDFs:

```sh
zemi connect https://kb.example.org ~/Documents/Obsidian/Notes --skip Private
zemi connect local ~/Documents/Obsidian/Notes      # the knowledge base run on this machine
zemi connect                                       # watch and manage the folders
zemi connect --background                          # keep them synced without the app open
```

The first time, it opens your browser to sign in and approve it: it gets a token for your library and
nothing else, which you can revoke under Your account, Tokens. The knowledge base run on this machine
needs no sign-in: `local`, or any address it is served at (`http://localhost:5173` in development),
reaches it with its key, wherever it is served now. The folder is kept as `Notes/` in your
library (`--name` names it otherwise). A file changed on one side is copied to the other; changed on
both, your machine's stands. Hidden files stay on your machine, but for a vault's settings the
knowledge base reads, and so do the subfolders and files `--skip` names.

`zemi connect` with no arguments opens an app in the terminal: each folder with its state, files and
when it last changed and was checked, and each file as it moves. Its keys add a folder (`a`, Tab
completing the path), remove one (`d`: stop syncing it, or also remove its files from your library),
choose what of it syncs from a tree of its files and folders (`e`: space switches one on or off),
sync now (`s`), pause (`p`), clear the activity (`c`), open your library's page (`o`), hand the
syncing to the background (`b`) and quit (`q`). It syncs while open, unless the background does; then it shows that progress,
and the folders it changes are taken up there. Off a terminal, `zemi connect` prints a line for each change instead.

```@raw html
<figure class="shot">
  <img src="./assets/connect-app.png" alt="zemi connect's app: the folders synced, with their state, and the files as they move">
</figure>
```

`--background` keeps the folders synced without the app open. For the knowledge base run on this
machine, the knowledge base syncs them itself, from the moment it is told and whenever it runs (as
the zemi extension, `zemi` or `zemi dev`), with nothing else to start; `--stop` stops it at once. For a knowledge base elsewhere, a service syncs
them from now and at every login (a launch agent on a Mac, a systemd user service on Linux), its log
in `~/.local/share/zemi/connect/connect.log`. `--status` says how the folders stand and who syncs
them, and `--stop` stops either. `--once` syncs once.

**Library**, in the menu under your badge at the top right, shows each folder in your library (its
files, the documents read from it, whether it is a vault or holds a bibliography, when it last
changed), how much of your space it uses, and each machine signed in to keep it in step: whether
`zemi connect` is syncing there now, and when it last synced. Signing a machine out there revokes
its sign-in. On the knowledge base run on this machine, it shows instead how this machine's
`zemi connect` stands: who syncs the folders, and those not in step.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/library-account-light.png" alt="Your library's page: its folders and the machines keeping it in step">
  <img class="dark-only" src="./assets/screenshots/library-account-dark.png" alt="Your library's page: its folders and the machines keeping it in step">
</figure>
```

### PDFs

A PDF anywhere in a library is read in full as a document, its owner's. The same file in two people's
libraries is one document, held for both; one no longer in anyone's library is removed.

A paper is one document whoever brings it in: once anyone adds it to the group's library, it is open
to every reader.

### Obsidian vaults

A folder holding `.obsidian` is read as an Obsidian vault, its notes as records. Each note is a
record: its title the `title` property, else its first heading, else its file's name; its date a date
property, else a daily note's day (by the vault's daily notes' folder and format), else when its file
changed. Its text keeps its headings; its properties follow it. Wikilinks become references to the
records of the notes they name, an embedded image a figure, and Dataview and Bases blocks and
`%% comments %%` are left out. The notes are read and embedded for searching, not summarized. Hidden
folders and the vault's templates folder are not read. A note moved keeps its record, and one deleted
is removed. Settings for Zemi go in `.zemi.toml` at the vault's root, every one optional:

```toml
skip = ["Drafts"]                          # folders not read
write = true                               # give paper notes their references (false: read only)
dates = ["date", "created", "timestamp"]   # the properties a note's date is taken from
arxiv = ["arxiv"]                          # the properties naming a paper by its arXiv id
doi = ["doi"]                              # and by its DOI
vault = "Field notes"                      # the vault's name in Obsidian, if not its folder's
```

A note's page in Zemi has **Open in Obsidian**, which opens the note in the vault Obsidian names by
its folder. If the vault was connected under another name (`zemi connect --name`), give its name in
Obsidian as `vault`.

A note naming a paper by an arXiv id or DOI (its `arxiv` or `doi` property) brings the paper in,
private to its owner unless the group has it, and the note's record and the notes linking to it refer
to the paper. Zemi writes only references into the vault: on each paper note, `zemi` (the paper's id),
`zemi-cite` (its citation, `[@arXiv:2401.00001]`, to copy into another note) and `zemi-page` (its page
here), and the paper's title, authors, arXiv id and DOI into those of the note's properties left empty,
as a template leaves them. Only those lines of the note change.

A citation in a note, `[@key]` as a notebook writes them (several as `[@a; @b]`, with words around
them as `[see @a, p. 3]`), becomes in the note's record references to the documents its keys name,
labelled as in prose: `(see Hale 2024, p. 3)`. A key the knowledge base has no document for is left
as written.

### The Obsidian plugin

The Obsidian plugin, in `obsidian/` (desktop only), keeps the knowledge base beside your notes.
`zemi obsidian VAULT` builds it and installs it in the vault (its folder, or the name of a vault
Obsidian has opened), turned on, and connects the vault as `zemi connect` does, which the plugin
needs: with the site `zemi connect` keeps folders at, else the knowledge base run here, which then
syncs it while it runs. The plugin is set to that site and the vault's folder in your library. Reload
Obsidian, allow community plugins in the vault if it asks, and sign in from the plugin's settings, in
your default browser, where you approve it reading the knowledge base, your library, and the tasks
and findings of your projects. For the
knowledge base run here, that browser needs its key: run `zemi open` first if it has not opened it
before. It gives:

- **The Zemi pane** (the ribbon's library icon): for a paper note, the paper's summary, topics and
  figures with its citation; for any note read into your library, its citation; and for either, the
  papers and notes nearest it, each with its page and a button inserting its citation.
- **Search Zemi and insert a citation**: search as you type, and the chosen document's `[@key]` goes
  where the cursor is.
- **Add the paper named here**: an arXiv id or DOI in the selection or on the line gets a note of its
  own in the papers folder (`Papers` unless set), linked from here; once the vault is synced, Zemi
  brings the paper in and fills the note's title and authors.
- **Citations by title**: a citation of documents the knowledge base has reads by their titles,
  each linked to its page: `[see @arXiv:1706.03762, p. 2]` shows as "(see Attention Is All You Need,
  p. 2)" in reading view, and in live preview until the cursor is in it. In source mode each key is
  underlined: hover over it for the document's title, authors and year, and Cmd-click (Ctrl-click) it
  to open its page. The note's text stays as written.
- **Zemi blocks**: a `zemi` code block shows what the knowledge base has, drawn each time the note is
  shown and never written into it. Its first line says what (**Insert a Zemi block** starts one):

  ````md
  ```zemi
  search: tidal mixing in estuaries
  limit: 5
  ```
  ````

  `search: <words>` lists the documents found, each with a button inserting its citation; `cited:`
  the documents the note cites, as references; `tasks: <PROJECT>` a project's tasks (narrowed by
  `status:` or `milestone:`, with subtasks given `all: yes`); `findings: <PROJECT>` its accepted
  findings (or those of `status:`). A sign-in from before the plugin asked for tasks shows no tasks or
  findings: sign out and in again.

- **Sync on save**: a moment after you stop editing, the plugin asks whoever syncs the vault (`zemi
  connect`, or the knowledge base run here) for a pass now, rather than at its next. `zemi obsidian`
  sets it up; the plugin's settings turn it off.

The plugin writes nothing into the vault but the citations, links and paper notes you ask for.

### Bibliographies

A `.bib` file in a library, BibTeX or BibLaTeX as JabRef, Zotero or another reference manager writes
it, is read entry by entry. Sync the folder that holds the file and its PDFs:

```sh
zemi connect https://kb.example.org ~/Documents/References
```

```text
References/
├── references.bib
├── papers/
│   └── hale2024.pdf
└── reports/
    └── lindqvist2025.pdf
```

```bibtex
@Article{hale2024,
  author  = {Hale, Rowan and Lindqvist, Bea},
  title   = {Bank Collapse as a Late Sediment Source},
  journal = {Journal of Field Hydrology},
  year    = {2024},
  file    = {:papers/hale2024.pdf:PDF},
}

@TechReport{lindqvist2025,
  author      = {Lindqvist, Bea},
  title       = {Sediment Transport in Braided Reaches},
  institution = {Field Hydrology Group},
  year        = {2025},
  file        = {:C\:\\Users\\bea\\References\\reports\\lindqvist2025.pdf:PDF},
}

@Misc{osei2026,
  author        = {Osei, Kwame},
  title         = {Tidal Mixing in Shallow Estuaries},
  year          = {2026},
  eprint        = {2601.00001},
  archivePrefix = {arXiv},
}

@Book{byron2019,
  author    = {Byron, Ada and Bj{\"o}rk, Lena},
  title     = {Field Methods for Rivers \& Lakes},
  publisher = {Riverside Press},
  year      = {2019},
}
```

Each entry comes in as the document it is, private to you as the rest of your library is. Above,
`hale2024` and `lindqvist2025` come in as their PDFs, `osei2026` as its arXiv paper and `byron2019` as
a book:

- **The PDF it links**, by its `file` field, when that PDF is in the folder you sync. It is read in
  full, under the entry's title, authors, year and DOI. A path is taken from the `.bib` file's folder,
  or from the file directory JabRef keeps in it (`@Comment{jabref-meta: fileDirectory:papers;}`). A
  path from another machine (`C:\Users\…`, or an absolute path outside the folder) is matched by how it
  ends, down to the file's name alone where only one file has it: `…\References\reports\lindqvist2025.pdf`
  finds `reports/lindqvist2025.pdf`.
- Else **its arXiv paper**, by `eprint` (with `archivePrefix` or `eprinttype` arXiv), an arXiv
  address, or arXiv's DOI.
- Else **the paper its DOI has a copy of**: its arXiv copy, or an open PDF OpenAlex knows.
- Else **a resource**, made of what the entry says: its type (a book, a report, a thesis, a web page),
  authors (a braced name, `{World Health Organization}`, is an organization), date, journal or book,
  publisher, address, when it was accessed, its abstract and note.

The file is read as BibTeX writes it: `@String` macros, `#` joining, braces or quotes, LaTeX accents
and commands (`{\"o}`, `\&`), and names in any of BibTeX's orders, `and others` ending a list as
"et al.". BibLaTeX's `date` is read as well as `year` and `month`. `crossref` and `xdata` are not
followed, so an entry takes nothing from the entry it names: give a chapter its book's title itself.

From Zotero, export a collection as BibTeX with **Export Files** and sync the folder it writes: the
`.bib` and the PDFs beside it in `files/`. A Better BibTeX export, which names the PDFs where Zotero
keeps them, is read too when the folder synced holds those PDFs. A group's Zotero library is kept in
step another way (see [Resources and Zotero](#Resources-and-Zotero)).

The entry's key cites its document for you: `[@hale2024]` in your notes and notebooks names it, as
`[@arXiv:2401.00001]` does, and the citations the Obsidian plugin inserts use your key. The bibliography a
notebook takes from the site (`/api/bib`, or `zemi bib`) has the entry under both keys. Your keys are
yours: another person's `hale2024` is theirs.

Zemi only reads the file, which stays your record. An entry edited is read again; one given a PDF
since it came in as a resource becomes the paper, in the resource's place; one removed lets its
document go, unless a PDF in your library is that document still. A PDF no entry links is read as any
PDF in your library. On your library's page, each `.bib` file shows its entries
and the documents they came in as, the entries whose linked PDFs are not in the folder, and what in
the file could not be read.

### Sharing and contributing

The Documents page lists your library (`my library`; everyone sees
theirs there), with who sees each document: private, shared with projects, or shared with everyone.
Select documents to act on them:

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/documents-sharing-light.png" alt="Your library on the Documents page, with who sees each document">
  <img class="dark-only" src="./assets/screenshots/documents-sharing-dark.png" alt="Your library on the Documents page, with who sees each document">
</figure>
```

- **Share with everyone**, or **with projects** you work in: they see it, and it stays yours. They see
  your changes as you make them, you can make it private again, and it goes when you remove it.
- **Contribute**: give the group a version of it, open to everyone or to projects, which stays when you
  leave. A paper becomes the group's. A note is copied into a record the group owns; contributing it
  again brings that copy up to date, keeping its links and the findings citing it. While your note is
  as you contributed it, your searches show the group's copy alone.
- **Remove from my library**: a PDF of yours goes from your library, and a document you no longer
  hold goes when no one else holds it. A note from a vault is deleted in the vault, and goes at the
  next sync. Removing one others see takes it from them, so contributing it first is offered.

Removing your library (`POST /api/library/remove`) takes its files and everything held for you alone,
shared or not. What you contributed stays, and so does what others hold too.

### The library store

For those who run the server: what libraries hold is kept in the site's library store, in a space of
each person's own:

```toml
[library]
store = "s3"               # or "dir:<path>"; without, a folder in the data directory
endpoint = "https://<account>.r2.cloudflarestorage.com"
bucket = "group-libraries"
credentials = "~/.config/zemi/library-credentials.toml"
max_gb = 10                # the most each person's space holds
```

Only the service reads the store; people reach their own space through the API (`/api/library/files`,
permission `library`). The store is kept apart from the dataset's, which others read: one that
overlaps it is refused.

## Reference lists

A paper read in full has the reference list in its text. A paper known only by its title and abstract
has the list Semantic Scholar keeps for it, or OpenAlex's for one Semantic Scholar does not know. The
lists are fetched when papers are recorded; **Fetch references** on the Manage page, or
`zemi references`, fetches them for papers already here. Nothing is summarized or embedded again.

A fetched list does what a list from the text does. The paper's page shows it under **References**,
with the papers here it cites, and those papers list it under **Cited by**. The explore page draws
the citations, and the works it cites count towards the missing works. Once the paper is read in full,
the list in its text is the one shown.

A paper whose list was fetched is not asked about again; one with no list found is asked again after
30 days. When Semantic Scholar or OpenAlex cannot be reached, or answers in a form Zemi does not
expect, the papers it did not answer for keep what they had and are asked again the next time, and
the service is left alone for ten minutes. The job says how many went unanswered and why. Requests go without a key unless `semantic_scholar_key` is set (see
[Other keys](configuration.md#Other-keys)): they then share Semantic Scholar's public allowance, which
is slower when it is busy.

## Dropping a document

Drop a document on the Documents page, with a reason if you like, and it is removed and kept out.
No source brings it back: not the Zotero library, a record source, a dataset pull or the arXiv watch.
Adding it by hand tells you who dropped it and why, and lets you add it anyway. The dropped view
lists what is kept out; restoring one lets its source bring it back on its next run.

## Findings

A finding is a claim, a Markdown write-up, and its evidence: papers (with the quoted passage),
records, notebooks, code, results, tasks and other findings. Agents draft them; people accept, contest or
supersede them. Every version is kept. A paper's or record's page lists the findings that cite it;
a record that changes marks them for a second look.

```@raw html
<figure class="shot">
  <img class="light-only" src="./assets/screenshots/finding-light.png" alt="A finding">
  <img class="dark-only" src="./assets/screenshots/finding-dark.png" alt="A finding">
</figure>
```


## Project files

Open **Project files** on a project's board to download its files. Contributors can upload a file
there or paste an existing `media/<hash>/<name>` reference from that project and choose **Keep on
project**. This also works for attachments uploaded before the list was available. An agent can
upload directly to the list by giving `media_upload` the project key. The file stays on the
project even when no note links to it.

## Comparing project files across instances

A shared Zemi service can serve the files people explicitly kept on a project directly to
another Zemi instance over HTTPS. On the receiving instance, run the following command against
a project with the same key. Supply the source grant through the environment variable
`ZEMI_PROJECT_READ_TOKEN`. The command exits successfully when both inventories and the bytes
of every file match. An empty project on either side is a valid inventory.

```sh
zemi verify-project-files https://source.example.org LAKE
```

A signed-in project owner or administrator with maintainer access can use the following API.
For browser writes, send the usual `X-Zemi: 1` header and the session cookie.

| Method | Path | Result |
| --- | --- | --- |
| POST | `/api/projects/LAKE/stream-grants` | Issue a 90-day grant. The response includes its ID and its secret once. |
| GET | `/api/projects/LAKE/stream-grants` | List grant IDs and expiry dates. |
| POST | `/api/projects/LAKE/stream-grants/<id>/revoke` | Stop future reads with this grant. |

The scope is `project:LAKE:read`. Authorization checks the project and the issuing person's
current access on every read. Send the grant as an HTTP Bearer token to these two endpoints
on the source origin. The receiving instance initiates the connection. When using an
authenticating reverse proxy, route these specific GET endpoints to Zemi over HTTPS so Zemi can
validate the grant. Keep the grant-management routes behind the usual login.

| GET endpoint | Response |
| --- | --- |
| `/federation/v1/projects/LAKE/files` | JSON inventory with `kind: "project-files"`, `format: 1`, `project`, and `files`. Each entry contains the project-local name, SHA-256 hash and byte size. |
| `/federation/v1/projects/LAKE/objects/<sha256>` | Original bytes of a file in that project's inventory. Several names can refer to these same bytes. |

The file inventory covers the board's **Project files** section. For tasks, note attachments,
findings and library state, use the project grant described below. Anyone who
has already downloaded a file can retain that copy after its grant expires or is revoked.

### Fork a project on another Zemi instance

A fork belongs to the receiving instance. Its project board shows the source HTTPS origin and the
snapshot date. Task numbers, including gaps, and links such as `/projects#LAKE-10/25` survive
the copy. Subsequent edits belong to the instance where they were made.

The following example uses the fictitious project `LAKE` and source `https://source.example.org`.
The source requires a shared service. Both administrators use authenticated sessions and the usual
`X-Zemi: 1` header for changes. Their reverse proxies must allow the corresponding Zemi federation
routes to authenticate the requests.

1. On the source, the project owner or administrator issues a grant with
   `POST /api/projects/LAKE/stream-grants` and JSON body `{"contents":"project"}`. The response
   includes the source read token. Existing grants and requests with an empty body cover kept files
   only. A full grant covers the project's Markdown and historical texts, including earlier
   revisions and the files they cite. Review that content before issuing the grant.
2. On the destination, an administrator with configuration permission uses
   `POST /api/federation/import-grants` with
   `{"origin":"https://source.example.org","project":"LAKE","read_papers":true}`.
   This issues a destination token for this origin and key for seven days, even if the project does
   not yet exist. The issuer becomes the local maintainer. With `read_papers` (the default), a
   successful new fork reads its missing public arXiv library papers on the destination. Set it
   to `false` to pull a compatible knowledge dataset first, or to defer the reading.
3. Send `POST /federation/v1/import` to the destination with the destination token in the
   Authorization bearer header and the source token in the JSON field `source_token`. The
   destination pulls directly from the registered HTTPS origin. It checks SHA-256 and length
   before making a project visible. The response includes the project key, snapshot digest,
   whether a project was created and the reading job ID when one was started.
4. An operator on the destination can perform the same pull with `zemi fork-project ORIGIN KEY`,
   using `ZEMI_PROJECT_READ_TOKEN` and `ZEMI_PROJECT_IMPORT_TOKEN` supplied by their secret manager.
   `zemi verify-project ORIGIN KEY` uses only the source credential. Its JSON report compares
   records, counts, task/event numbers, attachment names and content hashes. A difference gives a
   nonzero exit code. `zemi read-fork-papers KEY` resumes missing arXiv reads locally.

Retrying the same snapshot preserves local edits. An unrelated local project with the same key,
or a newer source snapshot beneath an existing fork, is refused. Expiry, revocation and loss of
the issuer's permissions stop further pulls. List destination grants with
`GET /api/federation/import-grants`. Revoke a destination token with
`POST /api/federation/import-grants/ID/revoke`; the source grant has its own revoke route above.

The source serves a versioned manifest at `/federation/v1/projects/LAKE/manifest`. Its `object`
names the SHA-256 of a JSON record containing the project, milestones, task tree and links,
events, note revisions, findings with versions, comments and evidence, library items with their
state and reasons, linked codebase identifiers, and the media inventory. Metadata and media bytes
are retrieved through `objects/SHA256`. A changed or unavailable object requires a fresh pull.
Limits per pull are 16 MiB for metadata, the destination's normal per-file upload limit, and 512 MiB
of distinct media. Missing media or broken internal relationships prevent the import.

Accounts and memberships are local. The source exports author display names. To also send author
account identifiers, an operator can add this setting on the source.

```toml
[federation]
author_emails = true
```

The destination associates these only with existing matching accounts. Email addresses
typed into project content remain part of the text. Paper and codebase entries are references;
a fork does not grant access to a local repository, copy PDFs or execute a referenced notebook.
Structured task links and finding evidence that point to another project keep their source origin.
Project chat, private notebook rooms, Git working directories and service configuration have their
own access and storage rules and are outside the project bundle.
