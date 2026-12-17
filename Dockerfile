# syntax=docker/dockerfile:1
# check=error=true

# This Dockerfile is designed for production, not development. Use with Kamal or build'n'run by hand:
# docker build -t ledger .
# docker run -d -p 80:80 -e RAILS_MASTER_KEY=<value from config/master.key> --name ledger ledger

# For a containerized dev environment, see Dev Containers: https://guides.rubyonrails.org/getting_started_with_devcontainer.html

# Make sure RUBY_VERSION matches the Ruby version in .ruby-version
ARG RUBY_VERSION=3.3.10
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

# Rails app lives here
WORKDIR /rails

# Install base packages and PostgreSQL 16 client (matching database server version)
RUN apt-get update -qq && \
    apt-get install -y curl gnupg2 lsb-release && \
    curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor -o /usr/share/keyrings/postgresql-keyring.gpg && \
    echo "deb [signed-by=/usr/share/keyrings/postgresql-keyring.gpg] http://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" > /etc/apt/sources.list.d/pgdg.list && \
    apt-get update -qq && \
    apt-get install --no-install-recommends -y curl libjemalloc2 libvips libpq-dev postgresql-client-16 tzdata && \
    ln -s /usr/lib/$(uname -m)-linux-gnu/libjemalloc.so.2 /usr/local/lib/libjemalloc.so && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Set production environment variables and enable jemalloc for reduced memory usage and latency.
ENV RAILS_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development" \
    LD_PRELOAD="/usr/local/lib/libjemalloc.so" \
    TZ="Asia/Shanghai"

# Throw-away build stage to reduce size of final image
FROM base AS build

# Install packages needed to build gems
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Install Node.js for asset compilation
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y nodejs npm && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Install application gems
COPY vendor/* ./vendor/
COPY Gemfile Gemfile.lock ./

RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    # -j 1 disable parallel compilation to avoid a QEMU bug: https://github.com/rails/bootsnap/issues/495
    bundle exec bootsnap precompile -j 1 --gemfile

# Copy application code
COPY . .

# Download Chart.js UMD bundle (public/assets is gitignored, download during build)
RUN mkdir -p public/assets && \
    curl -sL "https://cdn.jsdelivr.net/npm/chart.js@4.5.1/dist/chart.umd.min.js" \
    -o public/assets/chart.js.umd.js

# Install JavaScript dependencies
RUN npm install && \
    npm cache clean --force

# Precompile bootsnap code for faster boot times.
# -j 1 disable parallel compilation to avoid a QEMU bug: https://github.com/rails/bootsnap/issues/495
RUN bundle exec bootsnap precompile -j 1 app/ lib/

# Tailwind CSS is already compiled and committed to git
# RUN chmod +x ./bin/build-css && ./bin/build-css

# Remove devDependencies (Tailwind not needed for compilation anymore)
RUN npm prune --production && npm cache clean --force

# Precompiling assets for production without requiring secret RAILS_MASTER_KEY
RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile

# Verify no external CDN dependencies in importmap (production reliability)
RUN if grep -E "https://|http://" config/importmap.rb | grep -v "# "; then \
      echo "ERROR: External CDN URLs found in importmap.rb. All dependencies must be vendored."; \
      exit 1; \
    fi

# Verify vendor/javascript files exist for all pinned packages
RUN for pkg in "@hotwired--stimulus.js" "@hotwired--turbo.js" "@hotwired--turbo-rails.js" "@floating-ui--utils.js" "@floating-ui--core.js" "@floating-ui--dom.js"; do \
      if [ ! -f "vendor/javascript/$pkg" ]; then \
        echo "ERROR: Missing vendor/javascript/$pkg - required for production"; \
        exit 1; \
      fi; \
    done

# Verify Chart.js UMD bundle exists
RUN if [ ! -f "public/assets/chart.js.umd.js" ]; then \
      echo "ERROR: Missing public/assets/chart.js.umd.js - Chart.js will not work in production"; \
      exit 1; \
    fi

# Remove unnecessary files from the build context to reduce image size
# NOTE: vendor/javascript directory is preserved - contains vendored JS modules for production
RUN rm -rf .git .github .vscode .idea && \
    rm -rf test spec coverage doc docs && \
    rm -rf *.md LICENSE && \
    rm -rf .dockerignore docker-compose.yml && \
    rm -rf bin/dev bin/setup && \
    rm -rf script/ && \
    rm -rf node_modules && \
    find lib/tasks -name "*.rake" ! -name "import_pixiu.rake" ! -name "budgets.rake" ! -name "backfill_is_refund.rake" ! -name "agent_api.rake" -delete && \
    test -f lib/tasks/agent_api.rake && \
    find . -name "*.swp" -delete && \
    find . -name "*.swo" -delete && \
    find . -name "*~" -delete && \
    find . -name ".DS_Store" -delete




# Final stage for app image
FROM base

# Run and own only the runtime files as a non-root user for security
RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /bin/bash
USER 1000:1000

# Copy built artifacts: gems, application
COPY --chown=rails:rails --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --chown=rails:rails --from=build /rails /rails

# Entrypoint prepares the database.
ENTRYPOINT ["/rails/bin/docker-entrypoint"]

# Start server via Thruster by default, this can be overwritten at runtime
EXPOSE 80
CMD ["./bin/thrust", "./bin/rails", "server"]
