defmodule OptimalEngine.Release.DistributionTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    # Run the packaged launcher through the same environment hook as bin/optimal.
    # Stop before the release reads its build-time cookie or starts a node.
    File.mkdir_p!(Path.join(root, "bin"))
    File.cp!("deploy/miosa-template/start-engine", Path.join(root, "start-engine"))
    bin = Path.join(root, "bin/optimal")

    File.write!(bin, """
    #!/bin/sh
    export RELEASE_COMMAND="$1"
    . "$TEST_RELEASE_ENV"
    printf '%s %s' "$RELEASE_DISTRIBUTION" "${RELEASE_COOKIE:+provided}"
    """)

    File.chmod!(bin, 0o700)
    :ok
  end

  defp launch(dir, mode, cookie) do
    System.cmd("sh", [Path.join(dir, "start-engine")],
      env: [
        {"OPTIMAL_ENGINE_DB", Path.join(dir, "test.db")},
        {"TEST_RELEASE_ENV", Path.expand("rel/env.sh.eex")},
        {"RELEASE_DISTRIBUTION", mode},
        {"RELEASE_COOKIE", cookie}
      ],
      stderr_to_stdout: true
    )
  end

  test "a standalone release starts without distribution or a shared cookie", %{tmp_dir: dir} do
    assert {"none ", 0} = launch(dir, nil, nil)
    assert {"none ", 0} = launch(dir, "", "")
    assert {"none provided", 0} = launch(dir, nil, "from-operator")
  end

  test "an unknown mode fails before the release starts", %{tmp_dir: dir} do
    assert {message, 1} = launch(dir, "invalid", "from-operator")
    assert message =~ "RELEASE_DISTRIBUTION"
  end

  test "networked releases require an operator cookie", %{tmp_dir: dir} do
    for mode <- ["name", "sname"] do
      for cookie <- [nil, "", "optimal_engine_sandbox"] do
        assert {message, 1} = launch(dir, mode, cookie)
        assert message =~ "RELEASE_COOKIE"
      end

      assert {output, 0} = launch(dir, mode, "from-operator")
      assert output == "#{mode} provided"
    end
  end
end
