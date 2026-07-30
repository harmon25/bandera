defmodule Bandera.SupervisorTest do
  use ExUnit.Case, async: false

  alias Bandera.Store.Cache
  alias Bandera.Store.Persistent.Memory

  setup do
    on_exit(fn ->
      for key <- [:persistence, :store, :cache, :cache_bust_notifications] do
        Application.delete_env(:bandera, key)
      end

      Bandera.reload_config()
    end)

    :ok
  end

  defp child_ids(supervisor) do
    supervisor
    |> Supervisor.which_children()
    |> Enum.map(fn {id, _pid, _type, _mods} -> id end)
  end

  test "starting the supervisor reloads the config snapshot" do
    # Pollute the snapshot with one value, then change the env WITHOUT reloading.
    # If the supervisor didn't reload on start, the stale value would come back.
    Application.put_env(:bandera, :cache, enabled: true, ttl: 1)
    Bandera.reload_config()
    assert Bandera.Config.cache_ttl() == 1

    Application.put_env(:bandera, :cache, enabled: true, ttl: 1234)
    start_supervised!(Bandera.Supervisor)
    assert Bandera.Config.cache_ttl() == 1234
  end

  test "starts the cache and memory children with default config" do
    Application.delete_env(:bandera, :persistence)
    sup = start_supervised!(Bandera.Supervisor)

    ids = child_ids(sup)
    assert Cache in ids
    assert Memory in ids
    assert is_pid(GenServer.whereis(Cache))
    assert is_pid(GenServer.whereis(Memory))
  end

  test "end-to-end flag toggle works through the full stack" do
    Application.put_env(:bandera, :persistence, adapter: Memory)
    Application.put_env(:bandera, :store, Bandera.Store.TwoLevel)
    Application.put_env(:bandera, :cache, enabled: true, ttl: 900)
    start_supervised!(Bandera.Supervisor)

    refute Bandera.enabled?(:boot_flag)
    assert {:ok, true} = Bandera.enable(:boot_flag)
    assert Bandera.enabled?(:boot_flag)
  end

  test "starts no persistence process for the Ecto adapter" do
    Application.put_env(:bandera, :persistence,
      adapter: Bandera.Store.Persistent.Ecto,
      repo: Bandera.TestRepo
    )

    sup = start_supervised!(Bandera.Supervisor)

    ids = child_ids(sup)
    assert Cache in ids
    refute Memory in ids
  end

  @tag :redis
  test "starts the Redis persistence process when configured" do
    Application.put_env(:bandera, :persistence,
      adapter: Bandera.Store.Persistent.Redis,
      redis: [host: "localhost", port: 6379]
    )

    sup = start_supervised!(Bandera.Supervisor)

    ids = child_ids(sup)
    assert Cache in ids
    assert Bandera.Store.Persistent.Redis in ids
    refute Memory in ids
  end

  describe "notifications children" do
    test "starts no notifier when disabled (the default)" do
      Application.delete_env(:bandera, :cache_bust_notifications)
      sup = start_supervised!(Bandera.Supervisor)

      ids = child_ids(sup)
      refute Bandera.Notifications.PhoenixPubSub in ids
      refute Bandera.Notifications.Redis in ids
    end

    test "starts the configured PhoenixPubSub notifier and subscribes" do
      # Bandera.Dashboard.TestPubSub is started in test_helper, before any test
      # runs — mirroring a host app that starts its PubSub before
      # Bandera.Supervisor, which is the placement the moduledoc prescribes.
      Application.put_env(:bandera, :cache_bust_notifications,
        enabled: true,
        adapter: Bandera.Notifications.PhoenixPubSub,
        client: Bandera.Dashboard.TestPubSub
      )

      sup = start_supervised!(Bandera.Supervisor)

      assert Bandera.Notifications.PhoenixPubSub in child_ids(sup)
      assert is_pid(GenServer.whereis(Bandera.Notifications.PhoenixPubSub))
    end

    test "skips the notifier and logs when the adapter is unavailable" do
      Application.put_env(:bandera, :cache_bust_notifications,
        enabled: true,
        adapter: Bandera.Notifications.DoesNotExist
      )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          sup = start_supervised!(Bandera.Supervisor)
          refute Bandera.Notifications.DoesNotExist in child_ids(sup)
        end)

      assert log =~ "notifications are enabled but the adapter"
    end
  end

  describe "persistence backend selection" do
    test "memory adapter resolves by default" do
      Application.delete_env(:bandera, :persistence)
      Bandera.reload_config()
      assert Bandera.Config.persistence_adapter() == Bandera.Store.Persistent.Memory
    end

    test "redis adapter resolves when configured" do
      Application.put_env(:bandera, :persistence, adapter: Bandera.Store.Persistent.Redis)
      Bandera.reload_config()
      assert Bandera.Config.persistence_adapter() == Bandera.Store.Persistent.Redis
    end
  end

  describe "notifications selection" do
    test "disabled by default" do
      Application.delete_env(:bandera, :cache_bust_notifications)
      Bandera.reload_config()
      assert Bandera.Config.notifications_enabled?() == false
    end

    test "resolves the configured adapter when enabled" do
      Application.put_env(:bandera, :cache_bust_notifications,
        enabled: true,
        adapter: Bandera.Notifications.PhoenixPubSub
      )

      Bandera.reload_config()
      assert Bandera.Config.notifications_enabled?() == true
      assert Bandera.Config.notifications_adapter() == Bandera.Notifications.PhoenixPubSub
    end
  end
end
