CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);

CREATE TABLE "pasteboardHistories" (
  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
  "title" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
  "pasteboardTypes" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '[]',
  "deviceID" TEXT,
  "updateAt" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT (unixepoch())
, "createdAt" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0, "ocrText" TEXT) STRICT;

CREATE INDEX "index_pasteboardHistories_on_updateAt"
ON "pasteboardHistories" ("updateAt");

CREATE TABLE "pasteboardHistoryAssets" (
  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
  "pasteboardHistoryID" TEXT NOT NULL,
  "index" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0,
  "pasteboardType" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
  "data" BLOB NOT NULL,
  FOREIGN KEY ("pasteboardHistoryID")
    REFERENCES "pasteboardHistories" ("id")
    ON DELETE CASCADE
) STRICT;

CREATE INDEX "index_pasteboardHistoryAssets_on_pasteboardHistoryID_index"
ON "pasteboardHistoryAssets" ("pasteboardHistoryID", "index");

CREATE TABLE "pasteboardHistoryThumbnailAssets" (
  "pasteboardHistoryID" TEXT PRIMARY KEY NOT NULL,
  "kind" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
  "data" BLOB NOT NULL,
  FOREIGN KEY ("pasteboardHistoryID")
    REFERENCES "pasteboardHistories" ("id")
    ON DELETE CASCADE
) STRICT;

CREATE TABLE "snippetFolders" (
  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
  "title" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
  "index" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0,
  "isEnabled" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 1
) STRICT;

CREATE TABLE "snippets" (
  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
  "folderID" TEXT NOT NULL,
  "title" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
  "content" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
  "index" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0,
  "isEnabled" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 1,
  FOREIGN KEY ("folderID")
    REFERENCES "snippetFolders" ("id")
    ON DELETE CASCADE
) STRICT;

CREATE INDEX "index_snippetFolders_on_index"
ON "snippetFolders" ("index");

CREATE INDEX "index_snippets_on_folderID"
ON "snippets" ("folderID");

CREATE INDEX "index_snippets_on_index"
ON "snippets" ("index");

CREATE INDEX "index_snippets_on_folderID_index"
ON "snippets" ("folderID", "index");

CREATE VIRTUAL TABLE "snippetSearches"
USING fts5(
  "id" UNINDEXED,
  "title",
  "content",
  tokenize = 'trigram'
)
/* snippetSearches(id,title,content) */;

CREATE TRIGGER "insert_snippets_into_snippetSearches"
AFTER INSERT ON "snippets"
BEGIN
  DELETE FROM "snippetSearches"
  WHERE "id" = new."id";

  INSERT INTO "snippetSearches" ("id", "title", "content")
  VALUES (new."id", new."title", new."content");
END;

CREATE TRIGGER "update_snippets_in_snippetSearches"
AFTER UPDATE OF "id", "title", "content" ON "snippets"
BEGIN
  DELETE FROM "snippetSearches"
  WHERE "id" = old."id";

  INSERT INTO "snippetSearches" ("id", "title", "content")
  VALUES (new."id", new."title", new."content");
END;

CREATE TRIGGER "delete_snippets_from_snippetSearches"
AFTER DELETE ON "snippets"
BEGIN
  DELETE FROM "snippetSearches"
  WHERE "id" = old."id";
END;

CREATE INDEX "index_pasteboardHistories_on_createdAt"
ON "pasteboardHistories" ("createdAt");

CREATE VIRTUAL TABLE "pasteboardHistorySearches"
USING fts5(
  "id" UNINDEXED,
  "title",
  "ocrText",
  tokenize = 'trigram'
)
/* pasteboardHistorySearches(id,title,ocrText) */;

CREATE TRIGGER "insert_pasteboardHistories_into_pasteboardHistorySearches"
AFTER INSERT ON "pasteboardHistories"
BEGIN
  DELETE FROM "pasteboardHistorySearches"
  WHERE "id" = new."id";

  INSERT INTO "pasteboardHistorySearches" ("id", "title", "ocrText")
  VALUES (new."id", new."title", coalesce(new."ocrText", ''));
END;

CREATE TRIGGER "update_pasteboardHistories_in_pasteboardHistorySearches"
AFTER UPDATE OF "id", "title", "ocrText" ON "pasteboardHistories"
BEGIN
  DELETE FROM "pasteboardHistorySearches"
  WHERE "id" = old."id";

  INSERT INTO "pasteboardHistorySearches" ("id", "title", "ocrText")
  VALUES (new."id", new."title", coalesce(new."ocrText", ''));
END;

CREATE TRIGGER "delete_pasteboardHistories_from_pasteboardHistorySearches"
AFTER DELETE ON "pasteboardHistories"
BEGIN
  DELETE FROM "pasteboardHistorySearches"
  WHERE "id" = old."id";
END;
