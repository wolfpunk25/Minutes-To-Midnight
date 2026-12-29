CREATE TABLE feedback (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    message TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
--> statement-breakpoint
CREATE INDEX feedback_by_date ON feedback(created_at);
