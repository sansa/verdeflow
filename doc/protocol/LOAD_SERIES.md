# Load tests and series v1.0.0

**Status:** issue [#26](https://github.com/sansa/verdeflow/issues/26). This is how VerdeFlow measures the energy of a service under HTTP load. The manifest is the single source of truth for what is sent, how often, how many times, and against which baseline. Every figure in the results traces back to it.

## 1. Where things are defined

**In the UI:** on a plan page, under *New draft manifest*, choose the method **HTTP load test (coordinated)**. The form has three parts:
1. **Service under test:** base URL, service id, and load generator id.
2. **Requests:** one row per endpoint: name, method, path, and weight (with its share of the mix). Expand **Body** for a JSON body (validated as you type, with Format and Clear) or **Headers** for extra headers. Rows can be reordered or removed.
3. **Load, timing, and measurement:** concurrency, timeout, warm-up, measured window, cooldown, repetitions, baseline, order, and the channel that measures.

The manifest JSON is generated from the form (shown read-only), and Submit stays disabled until every field is valid. Edit and Duplicate on a load-test manifest reopen it in the form, and the manifest page's **Workload** card shows the mix. Everything below is what the form writes:

| What | Where | Notes |
| --- | --- | --- |
| Endpoints, method, payload, headers, mix | `workload` with `kind: http_load`, `schema_version: 1.1.0`: `config.requests[]`, each with `name`, `method`, `path`, `body`, `headers`, and `weight` | `path` is relative to `config.target_url` (plain `http://` only). `body` is any JSON value, sent as `application/json`. `weight` sets the request's share of the mix. |
| Concurrency, timeout | `workload.config.concurrency` (1–256), `timeout_s` | Closed loop: each worker keeps one keep-alive connection and sends its next request when the previous response is read. |
| Warm-up | `method.warmup_s` | Untimed load before the window (for example, JVM warm-up). It is excluded from the result. |
| Measured window | `method.measurement_window_s` | With `http_load`, the window is the **load period**: the load generator's own start and stop. |
| Repetitions | `repetitions` | How many loaded runs a series performs. |
| Baseline | `method.baseline: "idle"` | Each repetition is paired with an idle run: the target running, nothing sent, the same warm-up and window. |
| Order | `ordering.randomize`, `ordering.seed` | Pairs alternate (baseline then load, then load then baseline, and so on), or are shuffled reproducibly from the seed. |
| Pause between runs | `method.cooldown_s` | |
| Who takes part | `resources.target`, `resources.load_generator`, `resources.collector_host` | `http_load` requires a target and a load generator; an idle baseline requires a load generator. |
| What measures | `measurement.instruments[0]` (for example `rapl` on `reg:channel/package-0`) | The collector acquires for `warmup_s + measurement_window_s + 15 s`, which covers the coordination around the window. |

The server validates all of this on submission (layer 1 is `manifest.schema.json`, layer 2 is `plugins/workload.http_load-1.1.0.schema.json`), plus cross-field rules (`ManifestValidator`).

## 2. How a series runs

On the manifest page, **Run series** calls `POST /api/projects/:pid/manifests/:mid/series`. That creates an `Experiments::Series` with its plan (for example `baseline, load, load, baseline, …`), and `SeriesExecutionJob` then works through it one run at a time:

1. **Start the run:** `RunStarter` starts the run (condition `load` or `baseline`, series position), reserves the measurement channel, and issues a grant per participant.
2. **Launch the agents:** `AgentLauncher` starts three `vf-agent` processes on the control-plane host, each with its grant in `VF_AGENT_GRANT`:
   - the collector: `--measure`, acquiring;
   - the target: marks the service running; the service itself is external, for example the PetClinic container;
   - the load generator: `--load-generator`.
3. **Load generator steps:** the load generator fetches `GET /api/agent/attempts/:id/load_spec`, which is the manifest's mix serialized, with `mode: idle` for a baseline. It then reports `prepare`, then `warmup` (refused until the target is running), sends warm-up load, reports `start` (the window begins), sends the mix for the window, then `stop` and `complete`. The `complete` carries the load summary as `detail`.
4. **Measurement:** the collector uploads its samples, and analysis integrates only over the load generator's window.
5. **Pairing:** once both runs of a repetition exist, the loaded run is linked to its baseline (`baseline_run_id`).

The job waits for the agents up to the acquisition time plus 120 s. A run whose agents exit without concluding is failed, which frees its channel, so the series continues. **Cancel** stops the series after the run in progress.

This local mode runs every participant on the control-plane host, as in a laptop measuring a local container. For separate hosts, run `vf-agent` on each with its grant; the same load spec applies.

## 3. Results and where they come from

| Figure | Source |
| --- | --- |
| Gross energy, mean power, window | The run's result: the instrument's samples, analysed over the window |
| Requests, ok, errors, req/s, latency p50/p95/p99/max | The load generator's summary, overall and per request of the mix (`load.per_request`) |
| Net power | Loaded mean power minus its paired baseline's mean power |
| Net energy | Net power × the loaded window |
| Net energy per request | Net energy ÷ requests sent in the window |

Net figures require both results to be `valid`. Power, not energy, is subtracted, because the two windows differ slightly in length. They appear:
- **per run:** the runs list and the run page;
- **aggregated:** on the manifest page, which shows the mean and SD of net energy per request over the pairs, latency percentiles averaged per run, and the error rate; idle baselines are kept out of the energy statistics;
- **exported:** in `runs.csv` (columns `condition`, `baseline_run_id`, `load_*`, `latency_*`, `net_*`).

**Caveats:**
- RAPL measures the whole CPU package, including the load generator itself when it runs on the same host. Subtracting the baseline removes idle draw, but not unrelated activity during a run.
- Latency is measured by the closed-loop client, so it includes the client's own queueing.

## 4. API

| Endpoint | Purpose |
| --- | --- |
| `GET /api/projects/:pid/manifests/:mid/series` | The manifest's series (latest first): state, plan, progress, runs |
| `POST /api/projects/:pid/manifests/:mid/series` | Start a series. Returns 409 `series_active` if one is already running; 422 `agent_unavailable` if `vf-agent` is not built (`VERDEFLOW_AGENT_BIN`) |
| `POST /api/projects/:pid/series/:id/cancel` | Stop after the run in progress |
| `GET /api/agent/attempts/:id/load_spec?machine_identity=…` | The load generator's spec; requires its grant |

Configuration: `VERDEFLOW_AGENT_BIN` (default: the repository's `apps/agent/target/debug/vf-agent`) and `VERDEFLOW_AGENT_CONTROL_PLANE` (default `127.0.0.1:3000`).
