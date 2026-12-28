import { defineConfig } from "cf/config";

export default defineConfig({
	worker: {
		name: "rails-fast-cache",
		compatibilityDate: "2026-12-21",
		// The site answers only on its custom domain, attached in the dashboard. Both default to true while no domain is listed here.
		workersDev: false,
		previewUrls: false,
	},
});
