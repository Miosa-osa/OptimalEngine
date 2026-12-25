defmodule OptimalEngine.Store.ReadSnapshotInteractiveTest do
  use ExUnit.Case, async: false

  alias OptimalEngine.Store
  alias OptimalEngine.Store.ReadSnapshot

  test "concurrent short reads start a new snapshot for every caller" do
    if Store.selected?(Store.SQLite), do: assert(Process.whereis(ReadSnapshot))

    values =
      1..50
      |> Task.async_stream(
        fn n ->
          ReadSnapshot.interactive(fn snapshot ->
            ReadSnapshot.query(snapshot, "SELECT ?1", [n])
          end)
        end,
        max_concurrency: 25
      )
      |> Enum.to_list()

    assert values == Enum.map(1..50, &{:ok, {:ok, [[&1]]}})
  end

  test "a reader cannot write and a checkout after an exception sees the latest commit" do
    if Store.selected?(Store.SQLite) do
      :ok = Store.raw_execute("CREATE TABLE short_read_test (n INTEGER)")
      on_exit(fn -> Store.raw_execute("DROP TABLE IF EXISTS short_read_test") end)
      :ok = Store.raw_execute("INSERT INTO short_read_test VALUES (10)")
      query = "SELECT n FROM short_read_test"

      assert {:error, _} =
               ReadSnapshot.interactive(fn reader ->
                 ReadSnapshot.query(reader, "UPDATE short_read_test SET n=22")
               end)

      assert_raise RuntimeError, "cancelled", fn ->
        ReadSnapshot.interactive(fn reader ->
          assert {:ok, [[10]]} = ReadSnapshot.query(reader, query)
          :ok = Store.raw_execute("UPDATE short_read_test SET n=20")
          assert {:ok, [[10]]} = ReadSnapshot.query(reader, query)
          raise "cancelled"
        end)
      end

      for _ <- 1..5 do
        assert {:ok, [[20]]} = ReadSnapshot.interactive(&ReadSnapshot.query(&1, query))
      end
    end
  end
end
