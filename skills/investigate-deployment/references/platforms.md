# Where the version, logs and metrics are

Read-only commands only. Never `exec`, `restart`, `scale`, `apply`, `delete`, `rollout undo` or
change settings without the user's yes, and never in production. Replace `<...>` with the values
from the project's `AGENTS.md` or deploy config. Use `--since`/`--until` with the UTC window of
your test.

## Docker / Docker Compose
| need | command |
|---|---|
| what runs, since when | `docker ps --format '{{.Names}}  {{.Image}}  {{.Status}}'` |
| image, build commit | `docker inspect <c> --format '{{.Config.Image}} {{.Created}} {{index .Config.Labels "org.opencontainers.image.revision"}}'` |
| logs in a window | `docker logs <c> --timestamps --since <start UTC> --until <end UTC>` |
| memory / CPU now, limit | `docker stats --no-stream <c>`; limit: `docker inspect <c> --format '{{.HostConfig.Memory}}'` (bytes, 0 = none) |
| Compose services | `docker compose ps`, `docker compose logs --timestamps --since <start> <service>` |

The commit label exists only if the build sets it (`--label org.opencontainers.image.revision=$SHA`);
otherwise compare the image tag or digest with the CI build of the branch head.

## Kubernetes
| need | command |
|---|---|
| image running | `kubectl -n <ns> get deploy <app> -o jsonpath='{.spec.template.spec.containers[*].image}'` |
| rollout history | `kubectl -n <ns> rollout history deploy/<app>` |
| pods, restarts | `kubectl -n <ns> get pods -l app=<app> -o wide` |
| logs in a window | `kubectl -n <ns> logs deploy/<app> --timestamps --since-time=<start RFC3339>` (add `--previous` after a crash) |
| memory / CPU, limits | `kubectl -n <ns> top pod -l app=<app>`; limits: `kubectl -n <ns> get deploy <app> -o jsonpath='{.spec.template.spec.containers[*].resources}'` |
| why a pod died | `kubectl -n <ns> describe pod <pod>` (Last State, OOMKilled, Events) |

## systemd service on a VM
| need | command |
|---|---|
| state, start time, limit | `systemctl show <svc> -p ActiveState,ActiveEnterTimestamp,MemoryMax,MemoryCurrent` |
| logs in a window | `journalctl -u <svc> --since '<start UTC>' --until '<end UTC>' -o short-iso --utc` |
| deployed commit | `git -C <deploy dir> rev-parse HEAD` or the release folder / symlink name |

## A PaaS or hosting dashboard (any provider)
- Version: the app's **Deployments / Releases** page lists each deploy with its commit SHA and
  time. Record the one serving traffic.
- Logs: the log view filtered to the app/service and your UTC window; narrow by path or request id.
- Metrics: memory and CPU charts for the same window and instance, with the configured limit.
- Prefer the provider's MCP tools or CLI (read-only subcommands) if they are set up; otherwise the
  dashboard in the browser, signed in by the user (`remote-headless-browser`, user takeover).

## CI/CD
The deploy job of the workflow shows which commit was deployed where and when
(`gh run list --workflow <deploy workflow> --branch <branch> -L 5` if `gh` is signed in, or the
CI web UI). If the image tag is the commit SHA, the tag answers "which version" directly.

## Memory in MiB
Percent of limit to MiB: `pct / 100 x limit MiB` (512Mi = 512, 2Gi = 2048, 4Gi = 4096). Report the
percent, the MiB and the limit used.
