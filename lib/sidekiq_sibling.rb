# Runs Sidekiq in a process forked from the Puma web server once it has loaded the app (fork, 2026-12-01, to save
# memory on a 7 GB home server). Enabled with SIDEKIQ_IN_PUMA=true; see config/puma.rb.
#
# Why not Sidekiq's embedded mode (job threads inside the web process): Ruby runs one thread at a time per
# process, so a CPU-heavy sync would slow pages down. Here jobs and pages are separate processes, each with its
# own lock and CPU core, but the loaded app (~300 MB of code and data) is shared: a forked process shares its
# parent's memory pages until one of them writes to a page (copy-on-write).
#
# Puma runs in single mode (no idle master: measured, a master's copy of pages both children had rewritten was
# ~85 MB of waste). The web process forks Sidekiq, restarts it if it dies, and stops it when Puma stops.
module SidekiqSibling
  CHECK_EVERY = 5      # seconds between "is it still running?" checks
  STOP_TIMEOUT = 30    # Sidekiq finishes or requeues running jobs within its own 25 s timeout

  class << self
    def start
      return if @pid

      @parent_pid = Process.pid
      # Compact the heap and drop garbage before the first fork, so more of it stays shared.
      Process.warmup if Process.respond_to?(:warmup)
      spawn
      @monitor = Thread.new { monitor }
    end

    def stop
      return unless @pid && Process.pid == @parent_pid

      @stopping = true
      pid = @pid
      Process.kill("TERM", pid)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + STOP_TIMEOUT
      sleep 0.2 while alive?(pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      Process.kill("KILL", pid) if alive?(pid)
    rescue Errno::ESRCH
      nil
    end

    private
      def spawn
        @pid = fork { run_sidekiq }
        log "started Sidekiq (pid #{@pid})"
      end

      def monitor
        until @stopping
          _, status = Process.wait2(@pid)
          break if @stopping

          log "Sidekiq (pid #{@pid}) exited (#{status}); starting it again in #{CHECK_EVERY} s"
          sleep CHECK_EVERY
          spawn unless @stopping
        end
      rescue => e
        log "monitor failed: #{e.class}: #{e.message}"
      end

      def alive?(pid)
        Process.kill(0, pid)
        # Reaped by the monitor thread once it exits; until then a zombie still answers kill(0).
        !File.read("/proc/#{pid}/stat").split(") ", 2).last.start_with?("Z")
      rescue Errno::ESRCH, Errno::ENOENT
        false
      end

      def run_sidekiq
        Process.setproctitle("sidekiq (forked from puma)")
        require "sidekiq/cli"
        cli = Sidekiq::CLI.instance
        cli.parse([ "-C", "config/sidekiq.yml" ])
        # Sidekiq applies `Sidekiq.configure_server` blocks only in a process that loaded sidekiq/cli before the
        # app. The parent loaded the app as a web server, so Sidekiq stored them unapplied: apply them now (the
        # same thing Sidekiq.configure_embed does). They set Redis, middleware, and the cron and startup hooks.
        Array(Sidekiq.instance_variable_get(:@config_blocks)).each { |block| block.call(cli.config) }
        # boot_app: the app is already loaded. warmup: false, since compacting here would copy the shared memory.
        cli.run(boot_app: false, warmup: false)
      rescue SystemExit
        raise # Sidekiq's normal way out after a TERM
      rescue Exception => e # rubocop:disable Lint/RescueException
        warn "[sidekiq_sibling] Sidekiq crashed: #{e.class}: #{e.message}\n#{e.backtrace&.first(10)&.join("\n")}"
        raise
      end

      def log(message)
        $stdout.puts "[sidekiq_sibling] #{message}"
        $stdout.flush
      end
  end
end
