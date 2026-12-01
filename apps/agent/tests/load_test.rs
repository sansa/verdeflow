use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use verdeflow_agent::{run_http_load, HttpLoad};

/// A keep-alive HTTP server: answers every request on a connection, counting
/// connections and requests. `/chunked` answers chunked, `/missing` 404, the
/// rest with Content-Length.
fn spawn_server() -> (u16, Arc<AtomicUsize>, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let connections = Arc::new(AtomicUsize::new(0));
    let requests = Arc::new(AtomicUsize::new(0));
    let (c, r) = (connections.clone(), requests.clone());
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { break };
            c.fetch_add(1, Ordering::SeqCst);
            let r = r.clone();
            thread::spawn(move || {
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut writer = stream;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 {
                        return;
                    }
                    let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
                    loop {
                        let mut header = String::new();
                        if reader.read_line(&mut header).unwrap_or(0) == 0 {
                            return;
                        }
                        if header == "\r\n" {
                            break;
                        }
                    }
                    r.fetch_add(1, Ordering::SeqCst);
                    let response = match path.as_str() {
                        "/api/chunked" => "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n[1,2\r\n2\r\n,3\r\n1\r\n]\r\n0\r\n\r\n".to_string(),
                        "/api/missing" => "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\n\r\nnot found".to_string(),
                        _ => "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n[]".to_string(),
                    };
                    if writer.write_all(response.as_bytes()).is_err() {
                        return;
                    }
                }
            });
        }
    });
    (port, connections, requests)
}

#[test]
fn load_reuses_one_connection_per_worker_and_reads_both_framings() {
    let (port, connections, requests) = spawn_server();
    let paths = vec!["owners".to_string(), "chunked".to_string()];
    let load = HttpLoad::from_url(&format!("http://127.0.0.1:{port}/api"), &paths, 3).unwrap();
    assert_eq!(load.paths(), vec!["/api/owners", "/api/chunked"]);

    let stats = run_http_load(&load, Duration::from_millis(300));

    assert!(
        stats.total.requests > 20,
        "closed-loop load sends many requests: {stats:?}"
    );
    assert_eq!(
        stats.total.ok, stats.total.requests,
        "every response parsed as 2xx"
    );
    assert_eq!(stats.total.transport_errors, 0);
    assert_eq!(
        connections.load(Ordering::SeqCst),
        3,
        "keep-alive: one connection per worker"
    );
    assert_eq!(requests.load(Ordering::SeqCst) as u64, stats.total.requests);
    assert!(stats.total.percentile(50.0).unwrap() <= stats.total.percentile(99.0).unwrap());

    let json = stats.to_json(&load);
    assert!(json.starts_with("{\"kind\":\"http_load\""));
    assert!(json.contains(&format!("\"requests\":{}", stats.total.requests)));
    assert!(json.contains("\"concurrency\":3"));
}

#[test]
fn non_2xx_responses_and_a_down_target_are_counted_not_fatal() {
    let (port, _, _) = spawn_server();
    let load = HttpLoad::from_url(
        &format!("http://127.0.0.1:{port}/api"),
        &["missing".to_string()],
        1,
    )
    .unwrap();
    let stats = run_http_load(&load, Duration::from_millis(100));
    assert!(stats.total.http_errors > 0 && stats.total.ok == 0);

    // Nothing listens on this port: transport errors, no panic.
    let closed = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let down = HttpLoad::from_url(&format!("http://127.0.0.1:{closed}"), &[], 1).unwrap();
    let stats = run_http_load(&down, Duration::from_millis(120));
    assert!(stats.total.transport_errors > 0);
    assert_eq!(stats.total.ok, 0);
    assert_eq!(stats.total.percentile(50.0), None);
    assert!(stats.to_json(&down).contains("\"p50\":null"));
}

#[test]
fn urls_are_parsed_strictly() {
    let load = HttpLoad::from_url(
        "http://localhost:9966/petclinic/",
        &["/api/vets".to_string()],
        0,
    )
    .unwrap();
    assert_eq!(
        (load.host.as_str(), load.port, load.concurrency),
        ("localhost", 9966, 1)
    );
    assert_eq!(load.paths(), vec!["/petclinic/api/vets"]);
    assert!(HttpLoad::from_url("https://example.test", &[], 1).is_err());
    assert_eq!(HttpLoad::from_url("http://host", &[], 1).unwrap().port, 80);
}

/// A keep-alive server that records each request's method, path, headers, and body.
fn spawn_recording_server() -> (u16, Arc<std::sync::Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let seen = Arc::new(std::sync::Mutex::new(Vec::new()));
    let log = seen.clone();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { break };
            let log = log.clone();
            thread::spawn(move || {
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut writer = stream;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 {
                        return;
                    }
                    let mut length = 0usize;
                    let mut headers = Vec::new();
                    loop {
                        let mut header = String::new();
                        if reader.read_line(&mut header).unwrap_or(0) == 0 {
                            return;
                        }
                        if header == "\r\n" {
                            break;
                        }
                        if let Some(v) = header.to_ascii_lowercase().strip_prefix("content-length:")
                        {
                            length = v.trim().parse().unwrap();
                        }
                        headers.push(header.trim_end().to_string());
                    }
                    let mut body = vec![0u8; length];
                    std::io::Read::read_exact(&mut reader, &mut body).unwrap();
                    log.lock().unwrap().push(format!(
                        "{} | {} | {}",
                        line.trim_end(),
                        headers.join(";"),
                        String::from_utf8_lossy(&body)
                    ));
                    let status = if line.starts_with("POST") {
                        "201 Created"
                    } else {
                        "200 OK"
                    };
                    let response = format!("HTTP/1.1 {status}\r\nContent-Length: 2\r\n\r\n{{}}");
                    if writer.write_all(response.as_bytes()).is_err() {
                        return;
                    }
                }
            });
        }
    });
    (port, seen)
}

#[test]
fn a_load_spec_mix_sends_methods_bodies_headers_by_weight_and_reports_per_request() {
    let (port, seen) = spawn_recording_server();
    let spec = verdeflow_agent::LoadSpec::parse(&format!(
        r#"{{"mode":"load","warmup_s":0,"duration_s":0.3,"concurrency":2,"timeout_s":5,
            "target":{{"host":"127.0.0.1","port":{port},"base_path":"/petclinic"}},
            "requests":[
              {{"name":"list owners","method":"GET","path":"/petclinic/api/owners","headers":[],"body":null,"weight":3}},
              {{"name":"add owner","method":"POST","path":"/petclinic/api/owners",
                "headers":[["X-Trace","t\u00e9st"]],"body":"{{\"firstName\":\"Load\"}}","weight":1}}]}}"#
    ))
    .unwrap();
    assert!(!spec.idle);
    assert_eq!(
        spec.http.requests[1].body.as_deref(),
        Some("{\"firstName\":\"Load\"}")
    );
    assert_eq!(
        spec.http.requests[1].headers,
        vec![("X-Trace".to_string(), "tést".to_string())]
    );

    let stats = run_http_load(&spec.http, spec.duration);
    let lines = seen.lock().unwrap().clone();
    let posts: Vec<&String> = lines
        .iter()
        .filter(|l| l.starts_with("POST /petclinic/api/owners"))
        .collect();
    let gets = lines
        .iter()
        .filter(|l| l.starts_with("GET /petclinic/api/owners"))
        .count();
    assert!(
        !posts.is_empty() && gets > posts.len() * 2,
        "weights 3:1 -> {gets} GET vs {} POST",
        posts.len()
    );
    assert!(
        posts[0].contains("content-type: application/json")
            || posts[0].contains("Content-Type: application/json")
    );
    assert!(posts[0].contains("X-Trace: tést"));
    assert!(posts[0].ends_with("{\"firstName\":\"Load\"}"));

    assert_eq!(stats.per_request.len(), 2);
    assert_eq!(
        stats.per_request[0].requests + stats.per_request[1].requests,
        stats.total.requests
    );
    assert_eq!(stats.total.ok, stats.total.requests, "201 counts as ok");
    let json = stats.to_json(&spec.http);
    assert!(json.contains("\"per_request\":[{\"name\":\"list owners\",\"method\":\"GET\""));
    assert!(json.contains("\"name\":\"add owner\",\"method\":\"POST\""));
}

#[test]
fn an_unusable_load_spec_is_rejected() {
    use verdeflow_agent::LoadSpec;
    assert!(LoadSpec::parse("{}").is_err());
    assert!(LoadSpec::parse(r#"{"mode":"load","warmup_s":0,"duration_s":1,"concurrency":1,"target":{"host":"h","port":80},"requests":[]}"#).is_err());
    let bad_line = r#"{"mode":"load","warmup_s":0,"duration_s":1,"concurrency":1,"target":{"host":"h","port":80},
        "requests":[{"method":"GET","path":"/a b","weight":1}]}"#;
    assert!(
        LoadSpec::parse(bad_line).is_err(),
        "a space in the path would break the request line"
    );
    let idle = LoadSpec::parse(r#"{"mode":"idle","warmup_s":2,"duration_s":5,"concurrency":4,"target":{"host":"h","port":80},
        "requests":[{"path":"/x"}]}"#).unwrap();
    assert!(idle.idle);
    assert_eq!(idle.http.requests[0].method, "GET");
}

#[test]
fn a_fixed_rate_sends_on_schedule_and_reports_the_rate() {
    let (port, _, requests) = spawn_server();
    let mut load = HttpLoad::from_url(
        &format!("http://127.0.0.1:{port}/api"),
        &["a".to_string(), "b".to_string()],
        4,
    )
    .unwrap();
    load.rate_rps = Some(200.0);

    let stats = run_http_load(&load, Duration::from_millis(500));

    // 200 req/s for 0.5 s: about 100 requests, not the closed loop's thousands.
    assert_eq!(
        stats.total.requests, 100,
        "200 req/s x 0.5 s: exactly 100 scheduled slots"
    );
    assert_eq!(requests.load(Ordering::SeqCst) as u64, stats.total.requests);
    assert_eq!(
        stats.per_request[0]
            .requests
            .abs_diff(stats.per_request[1].requests),
        0,
        "the mix alternates exactly"
    );
    // Every slot scheduled before the deadline is sent, even if the host is
    // busy and some go out late, so the count is exact; lateness is not (it
    // depends on how promptly the OS wakes the workers), so it is not asserted.
    assert!(stats.total.late <= stats.total.requests);
    let json = stats.to_json(&load);
    assert!(json.contains(&format!(
        "\"mode\":\"fixed_rate\",\"rate_rps\":200.00,\"late\":{}",
        stats.total.late
    )));
}

#[test]
fn a_rate_the_workers_cannot_keep_is_reported_as_late() {
    // A server that answers in ~20 ms: one worker can do at most ~50 req/s.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { break };
            thread::spawn(move || {
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut writer = stream;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 {
                        return;
                    }
                    loop {
                        let mut h = String::new();
                        if reader.read_line(&mut h).unwrap_or(0) == 0 || h == "\r\n" {
                            break;
                        }
                    }
                    thread::sleep(Duration::from_millis(20));
                    if writer
                        .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}")
                        .is_err()
                    {
                        return;
                    }
                }
            });
        }
    });
    let mut load = HttpLoad::from_url(&format!("http://127.0.0.1:{port}"), &[], 1).unwrap();
    load.rate_rps = Some(200.0);
    let stats = run_http_load(&load, Duration::from_millis(400));
    assert!(
        stats.total.late > 0,
        "behind schedule: {:?}",
        stats.total.late
    );
    assert!(stats.rps() < 150.0, "achieved {} req/s", stats.rps());
    // Latency counts from the scheduled time, so queueing shows up.
    assert!(stats.total.percentile(95.0).unwrap() > 40.0);
}
