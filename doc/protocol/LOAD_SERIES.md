# Load tests and series v1.0.0

**Status:** issue [#26](https://github.com/sansa/verdeflow/issues/26). This is how VerdeFlow measures the energy of a service under HTTP load. The manifest is the single source of truth for what is sent, how often, how many times, and against which baseline. Every figure in the results traces back to it.

## 1. Where things are defined

**In the UI:** on a plan page, under *New draft manifest*, choose the method **HTTP load test (coordinated)**. The form has three parts:
1. **Service under test:** base URL, service id, and load generator id.
2. **Requests:** one row per endpoint: name, method, path, and weight (with its share of the mix). Expand **Body** for a JSON body (validated as you type, with Format and Clear) or **Headers** for extra headers. Rows can be reordered or removed.
3. **Load, timing, and measurement:**
   - the load model (**fixed rate** or closed loop), the rate, and concurrency or the maximum requests in flight;
   - timeout, warm-up, measured window, cooldown, and repetitions;
   - **what to measure** (the whole mix, or each request separately), the baseline, the order, and the channel that measures.

The manifest JSON is generated from the form (shown read-only), and Submit stays disabled until every field is valid. Edit and Duplicate on a load-test manifest reopen it in the form, and the manifest page's **Workload** card shows the mix. Everything below is what the form writes:

| What | Where | Notes |
| --- | --- | --- |
| Endpoints, method, payload, headers, mix | `workload` with `kind: http_load`, `schema_version: 1.1.0`: `config.requests[]`, each with `name`, `method`, `path`, `body`, `headers`, and `weight` | `path` is relative to `config.target_url` (plain `http://` only). `body` is any JSON value, sent as `application/json`. `weight` sets the request's share of the mix. |
| Load model, rate | `workload.config.rate_rps` (`http_load` **1.2.0**) | **Fixed rate (open loop):** requests are scheduled at `rate_rps` in total, and every run gets the same load. Without it, the load is a closed loop that runs at the service's own pace, so throughput varies between runs. At a fixed rate, latency is measured from each request's scheduled time, so queueing is not hidden, and requests sent more than 10 ms behind schedule are reported as `late`. |
| Concurrency, timeout | `workload.config.concurrency` (1–256), `timeout_s` | Closed loop: the number of workers, each on one keep-alive connection. Fixed rate: the most requests in flight. |
| What to measure | `method.profile`: `mix` (the default) or `per_request` | `per_request` runs each request of the mix **on its own**: one loaded run per request per repetition, all sharing that repetition's idle baseline, with the order rotating between repetitions. Each request type's net energy per request is then **measured**, not apportioned. |
| Warm-up | `method.warmup_s` | Untimed load before the window (for example, JVM warm-up). It is excluded from the result. |
| Measured window | `method.measurement_window_s` | With `http_load`, the window is the **load period**: the load generator's own start and stop. |
| Repetitions | `repetitions` | How many loaded runs a series performs. |
| Baseline | `method.baseline: "idle"` | Each repetition is paired with an idle run: the target running, nothing sent, the same warm-up and window. |
| Order | `ordering.randomize`, `ordering.seed` | Pairs alternate (baseline then load, then load then baseline, and so on), or are shuffled reproducibly from the seed. |
| Pause between runs | `method.cooldown_s` | |
| Series warm-up | `method.series_warmup_s` | Before the first measured run, a **prime run** applies the whole mix at the same load for this long, so a freshly started service is warm (JIT, caches, connection pools). It is a real, recorded run (condition `prime`, shown as P), but it is **excluded from every statistic and comparison**. Without it, a run against a cold JVM can fall far behind a fixed rate and come out `partial`. |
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

## 4. Energy per request type

In a mixed run, every request type shares one power reading, so it cannot honestly be split between them; splitting by latency share, for example, would be a model. A per-request profile measures each type directly: the same fixed rate, the same window, and the same baseline. The manifest page ranks the types by net energy per request (mean, 95% CI, cost relative to the cheapest, throughput, latency, errors, late requests). That shows which endpoint to optimize first.

## 5. Comparing manifests (A/B)

**Compare…** on a manifest opens `/projects/:id/compare?a=…&b=…`.
- **Metrics:** for each metric (net energy per request, net power, loaded power, throughput, latency p50/p95, error rate) it shows A and B as mean ± SD with n runs, and the difference B − A with its **95% confidence interval and p-value (Welch's t-test)**.
- **Verdict:** "B better" or "B worse" only when the interval excludes zero, otherwise "no clear difference".
- **Per request type:** with per-request profiles on both sides, each type is also compared, matched by method and path.
- **Setup differences:** the page warns when the two manifests differ in instrument, load model or rate, window, or what is measured.

The service's own configuration (image, JVM flags, database) is not in the manifest, so record it in the plan title.

## 6. API

| Endpoint | Purpose |
| --- | --- |
| `GET /api/projects/:pid/manifests/:mid/series` | The manifest's series (latest first): state, plan, progress, runs |
| `POST /api/projects/:pid/manifests/:mid/series` | Start a series. Returns 409 `series_active` if one is already running; 422 `agent_unavailable` if `vf-agent` is not built (`VERDEFLOW_AGENT_BIN`) |
| `POST /api/projects/:pid/series/:id/cancel` | Stop after the run in progress |
| `GET /api/agent/attempts/:id/load_spec?machine_identity=…` | The load generator's spec; requires its grant |

Configuration: `VERDEFLOW_AGENT_BIN` (default: the repository's `apps/agent/target/debug/vf-agent`) and `VERDEFLOW_AGENT_CONTROL_PLANE` (default `127.0.0.1:3000`).
