"""`python -m verdeflow_collector.quiet`: wait for a quiet host before a run
starts (see host_checks.wait_quiet). The measurement spec on stdin; the result
({quiet, waited_s, power_w, ...}) on stdout."""
from .host_checks import main

if __name__ == "__main__":
    raise SystemExit(main())
