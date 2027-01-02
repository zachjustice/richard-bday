# Blanksies

A Rails application for playing collaborative fill-in-the-blank stories with friends.

## Development Setup

### Prerequisites
- Ruby 3.4.1
- SQLite3
- Foreman
- Deno (for the JS unit test suite under `test/javascript/`) — `brew install deno`

### Local Development
```bash
# Install dependencies
bundle install

# Setup database
bin/rails db:setup

# Setup RAILS_MASTER_KEY
# Copy over config/master.key or create a new one

# Start the server; use ./bin/dev for tailwindcss
./bin/dev
# For http instead of https; defaults to https 'cause the discord activity url override requires https
SSL=0 ./bin/dev
```

### Running Tests
```bash
# Ruby tests
bin/rails test

# JS unit tests (pure-function modules under app/javascript/lib/)
deno test test/javascript/ --allow-read
```

### Manual Deployment (if needed)
```bash
# Install Kamal locally
gem install kamal

# Deploy manually
kamal deploy
```

### Retiring standalone workers

Solid Queue runs inside the web container. Kamal stops managing a role when
it leaves `config/deploy.yml`. A surviving `job` container can take work from
the shared queue and broadcast obsolete game screens. The post-deploy hook
reports any running Blanksies `job` containers on the deployment host. A
failed check leaves the deployed web release running.

1. Check `bin/kamal app version` and verify the current web container has a
   healthy Solid Queue worker in its logs. Inspect the reported container's
   image and role and confirm it belongs to the retired deployment.
2. During a quiet period, gracefully stop only the confirmed obsolete
   container with `bin/kamal server exec 'docker stop --timeout 60 CONTAINER_NAME'`.
   Keep the shared storage volume intact.
3. Run `.kamal/hooks/post-deploy` again. In a game, check that the host's
   accessible answer and vote totals follow the player checkmarks and that
   voting starts with the configured voting time.

### Editor Management
```bash
# Invite a new editor by email (sends invitation email)
bundle exec rake "editors:invite[email@example.com]"

# Create an editor directly (for testing)
bundle exec rake "editors:create[username,password,email]"

# List all editors
bundle exec rake editors:list

# Delete an editor
bundle exec rake editors:delete[username]
```

#### Editor password changes

Each password change runs in a single database transaction with the
credential clean-up below. If the new password is rejected, nothing changes.

| Change path | Sessions | Pending reset links |
| --- | --- | --- |
| Reset link (`/editor/reset_password/:token`) | All of the editor's sessions are signed out | The used link and all other pending links are invalidated |
| Settings page (current password required) | Other sessions are signed out; the current session stays signed in | All pending links are invalidated |

A reset link works once. When it is submitted twice at the same time, only
one submission changes the password and the other is told the link is invalid.
A rejected password does not use up the link. Asking for a new link
invalidates earlier links only after the new one is saved. If it can't be
saved, the earlier link still works.

### Database Backup & Restore
```bash
# Backup
bin/backup-db development
bin/backup-db production

# Restore
bin/restore-db development backups/development_backup_20260207_143000.sqlite3
bin/restore-db production backups/production_backup_20260207_143000.sqlite3
```

### Scaling Notes

The production droplet is a 1 GB / 1 vCPU DigitalOcean instance, which is tight for
Rails 8 + Solid Queue. A few things are trimmed to fit and should be reversed when
the droplet is sized up:

- `config/deploy.yml` — Bump up `WEB_CONCURRENCY: 0` (Puma single mode), `JOB_CONCURRENCY: 1`,
  `RAILS_MAX_THREADS: 4`. The commented-out `job:` role can be enabled for a dedicated
  jobs container. Remove `SOLID_QUEUE_IN_PUMA` from the web environment first.
  Puma checks whether the variable is set, so even the string `"false"` enables
  the worker. Update the retired-role check in `.kamal/hooks/post-deploy` and its test.
- `config/queue.yml` — Solid Queue workers run with `threads: 2`. Bump back to 3+ when
  RAM allows.
- `config/recurring.yml` — recurring jobs are disabled in production to avoid spawning
  a Solid Queue scheduler process (~150 MB). Until re-enabled, run these manually:
  ```bash
  kamal app exec --reuse "bin/rails runner 'SolidQueue::Job.clear_finished_in_batches(sleep_between_batches: 0.3)'"
  kamal app exec --reuse "bin/rails runner 'CleanupExpiredTokensJob.perform_now'"
  ```

The droplet also has a 1 GB swapfile and the Dockerfile preloads jemalloc (cuts Ruby
RSS ~25-40%).

Once on a 2 GB+ host, the right order to undo these is to (1) re-enable
`recurring.yml` (2) bump worker threads and (3) enable the `job:` role.

### Useful Commands
```bash
# View logs
kamal app logs

# Access Rails console
kamal app exec --interactive --reuse "bin/rails console"

# SSH into container
kamal app exec --interactive --reuse "bash"

# Setup local tunnel for discord activity
cloudflared tunnel --url http://127.0.0.1:3000
# Then, update target root mapping on 'Activity URL Mappings' page
# https://discord.com/developers/applications/1469881527532785987/embedded/url-mappings
```
