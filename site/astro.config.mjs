import { defineConfig } from "astro/config";
import cloudflare from "@astrojs/cloudflare";

// A static page: images are made at build time and there are no sessions, so the Worker needs no Images or KV binding.
export default defineConfig({
  site: "https://rails-fast-cache.filippoliverani.com",
  adapter: cloudflare({ imageService: "compile" }),
  session: false,
});
