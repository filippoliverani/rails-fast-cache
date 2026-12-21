import { defineConfig } from "cf/config";

export default defineConfig({
	worker: {
		name: "rails-fast-cache",
		compatibilityDate: "2026-12-21",
	},
});
