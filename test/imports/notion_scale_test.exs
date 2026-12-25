defmodule OptimalEngine.Imports.NotionScaleTest do
  @moduledoc """
  The size criterion, run the way MIOSA calls the Engine: a 100 MB synthetic
  Notion export sits behind a presigned-style URL, `POST /api/import/notion`
  names it as `source_url` with an `Idempotency-Key`, the job downloads and
  imports it, and `GET /api/import/notion/:job_id` is polled until it is
  done. Within ten minutes of the POST, sampled pages are searchable with
  citations to their own URIs, and the hierarchy holds: the `child_of` and
  `links_to` edges are all there and point at the right pages.

  Excluded by default (`:notion_scale`); run it with

      mix test test/imports/notion_scale_test.exs --only notion_scale

  `NOTION_SCALE_MB` sets the Markdown and CSV text in MB (default 100),
  `NOTION_SCALE_ASSET_MB` adds incompressible attachments (default 0), which
  grow the zip without adding pages, and `NOTION_SCALE_SOURCE=upload` posts
  the zip as the body instead of a URL. The test prints its timings.
  """

  use ExUnit.Case, async: false

  @moduletag :notion_scale
  @moduletag timeout: :infinity

  # Keep scale data out of other tests, particularly full-store backups.
  test "a 100 MB export is searchable with citations within ten minutes and keeps its hierarchy" do
    OptimalEngine.Store.Disposable.with_env(fn _root, env ->
      script = Path.expand("../support/notion_scale.exs", __DIR__)
      {_, status} = System.cmd("mix", ["run", "--no-compile", script], env: env, into: IO.stream())
      assert status == 0
    end)
  end
end
