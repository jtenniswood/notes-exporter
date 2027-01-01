// Run with osascript -l JavaScript. Transfer HTML through a JSON file.
ObjC.import("Foundation");

function revision(note) {
    return [note.name(), note.modificationDate().toISOString()];
}

function inventory(app) {
    const folders = [];
    const seen = new Set();
    for (const account of app.accounts()) {
        const accountName = account.name();
        const accountID = account.id();
        function visit(folder, parent) {
            const id = folder.id();
            if (seen.has(id)) return;
            seen.add(id);
            const name = folder.name();
            if (name === "Recently Deleted") return;
            const path = parent.concat(name);
            const ids = folder.notes.id();
            const titles = folder.notes.name();
            const dates = folder.notes.modificationDate();
            const locked = folder.notes.passwordProtected();
            if ([titles, dates, locked].some(values => values.length !== ids.length)) {
                throw new Error("Notes changed during inventory. Run sync again.");
            }
            folders.push({
                id, accountID, account: accountName, path,
                notes: ids.map((id, index) => ({
                    id, revision: [titles[index], dates[index].toISOString()], locked: locked[index]
                }))
            });
            for (const child of folder.folders()) visit(child, path);
        }
        // Notes also exposes nested folders in the account's folder collection.
        for (const folder of account.folders()) {
            if (folder.container().id() === accountID) visit(folder, []);
        }
    }
    return folders;
}

function run(argv) {
    try {
        const input = $.NSString.stringWithContentsOfFileEncodingError(
            argv[0], $.NSUTF8StringEncoding, null
        );
        const cmd = JSON.parse(ObjC.unwrap(input));
        const app = Application("/System/Applications/Notes.app");
        if (cmd.operation === "inventory") return JSON.stringify({folders: inventory(app)});
        if (cmd.operation === "create") {
            const folder = app.folders.byId(cmd.folder);
            const note = app.Note({name: cmd.title, body: cmd.body});
            folder.notes.push(note);
            return JSON.stringify({id: note.id(), revision: revision(note)});
        }

        const note = app.notes.byId(cmd.id);
        if (note.passwordProtected()) throw new Error("Note is password protected.");
        const before = revision(note);
        if (JSON.stringify(before) !== JSON.stringify(cmd.revision)) {
            throw new Error("Apple Notes changed during sync. Run sync again.");
        }
        const body = note.body();
        const attachments = note.attachments().length;
        if (cmd.operation === "read") {
            return JSON.stringify({body, attachments});
        }
        if (cmd.operation === "update") {
            if (attachments || /<(?:object|attachment|img|audio|video|iframe)\b/i.test(body)) {
                throw new Error("Updating this note could remove its attachments.");
            }
            if (JSON.stringify(revision(note)) !== JSON.stringify(before)) {
                throw new Error("Apple Notes changed during sync. Run sync again.");
            }
            note.body = cmd.body;
            return JSON.stringify({revision: revision(note)});
        }
        throw new Error("Unknown destination sync operation.");
    } catch (error) {
        return JSON.stringify({error: String(error)});
    }
}
