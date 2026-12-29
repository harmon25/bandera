defmodule Bandera.Supervisor do
  @moduledoc """
  Top-level supervisor for all Bandera runtime processes.

  Bandera is a *library* — it starts nothing on its own. Add this supervisor to
  your application's supervision tree, and it starts every process your runtime
  config requires:

      children = [
        # ... your other children ...
        Bandera.Supervisor
      ]

  ## What it starts

    * `Bandera.Store.Cache` — always (the ETS read cache; bypassed at lookup
      time when the cache is disabled, so it can be toggled at runtime)
    * the configured persistence process, if any — `Bandera.Store.Persistent.Memory`
      and `Bandera.Store.Persistent.Redis` own a process; the Ecto adapter uses
      your own Repo, so Bandera starts nothing for it
    * the configured cache-bust notifications adapter, when notifications are
      enabled (see `Bandera.Notifications`)

  ## Placement in your tree matters

  Children are resolved from runtime config at `init/1`, and some depend on
  processes owned by *your* application:

    * `Bandera.Notifications.PhoenixPubSub` subscribes to your PubSub instance
      in its `init/1` — place `Bandera.Supervisor` **after**
      `{Phoenix.PubSub, name: MyApp.PubSub}`.
    * `Bandera.Store.Persistent.Redis` connects on boot, and `Bandera.Usage`
      (started separately) flushes through your Repo — place the supervisor
      after the processes your config depends on.

  Starting the supervisor also re-reads all Bandera config into the runtime
  snapshot (`Bandera.Config.reload/0`).
  """

  use Supervisor

  require Logger

  @doc "Starts the Bandera supervisor. Accepts `:name` (default `Bandera.Supervisor`)."
  @spec start_link(keyword) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    Bandera.Config.reload()
    Supervisor.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl Supervisor
  def init(_opts) do
    children =
      [Bandera.Store.Cache | persistence_children()] ++ notification_children()

    Supervisor.init(children, strategy: :one_for_one)
  end

  # Start the process the configured persistence adapter needs (if any):
  # Memory owns an ETS table; Redis owns a Redix connection; Ecto uses the host
  # app's own Repo, so Bandera starts nothing for it.
  defp persistence_children do
    case Bandera.Config.persistence_adapter() do
      Bandera.Store.Persistent.Memory -> [Bandera.Store.Persistent.Memory]
      Bandera.Store.Persistent.Redis -> [Bandera.Store.Persistent.Redis]
      _other -> []
    end
  end

  defp notification_children do
    adapter = Bandera.Config.notifications_adapter()

    cond do
      not Bandera.Config.notifications_enabled?() ->
        []

      Code.ensure_loaded?(adapter) ->
        [adapter]

      true ->
        Logger.error(
          "[Bandera] notifications are enabled but the adapter #{inspect(adapter)} is not " <>
            "available. Add its dependency (e.g. :phoenix_pubsub) to your deps."
        )

        []
    end
  end
end
