--!strict
-- The one Jira issue shape every Jira module shares. Pure: types only, so
-- itemview, itemmodel, itemact and jira can all require it without a cycle.

export type Issue = {
	key: string, -- "PLAT-123"
	summary: string,
	status: string, -- status.name, e.g. "In Progress"
	status_category: string, -- status.statusCategory.key: "new" | "indeterminate" | "done" ("" if unknown)
	type: string, -- issue type name, e.g. "Bug", "Story", "Task"
	priority: string?, -- priority.name, nil when the issue has none
	assignee: string?, -- assignee.displayName, nil when unassigned
	project: string, -- project.key, e.g. "PLAT"
	updated: string, -- ISO timestamp as twg prints it
	url: string, -- browse URL (https)
}

return {}
