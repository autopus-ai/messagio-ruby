# frozen_string_literal: true

module Msgmcp
  # The retry rule of generated operations. The contract's x-msgmcp-retry on the
  # descriptor decides whether a call may repeat at all; nothing here looks at the method or the
  # key. Only 429, 5xx and network failures repeat, the key and the body bytes stay the ones the
  # first attempt sent, and max_retries 0 is one attempt.
  module Retry
    DEFAULT_MAX_RETRIES = 2
    DEFAULT_TOTAL_TIMEOUT = 60
    MAX_TOTAL_TIMEOUT = 90
    # A longer Retry-After is not waited out: the failure returns at once, with retry_after.
    MAX_RETRY_AFTER_WAIT = 30.0
    BACKOFF_BASE = 0.5
    BACKOFF_CAP = 8.0

    # The monotonic time, sleep and randomness the rule runs on.
    class Clock
      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def sleep(seconds)
        Kernel.sleep(seconds)
      end

      def random
        Kernel.rand
      end
    end

    SYSTEM_CLOCK = Clock.new

    # One call: how many attempts it started and when its deadline falls.
    class Run
      attr_reader :attempts, :clock

      def initialize(operation, timeout, max_retries, total_timeout, call_max_retries, clock)
        wanted = call_max_retries.nil? ? max_retries : call_max_retries
        valid_total = total_timeout.is_a?(Numeric) && total_timeout.positive? && total_timeout <= MAX_TOTAL_TIMEOUT
        Msgmcp.fail!(ValidationError.new) unless wanted.is_a?(Integer) && wanted.between?(0, 5) && valid_total

        @clock = clock || SYSTEM_CLOCK
        @attempts = 0
        @timeout = timeout
        @max_retries = %w[safe keyed].include?(operation.retry) ? wanted : 0
        @deadline = @max_retries.zero? ? nil : @clock.now + total_timeout
      end

      # Starts an attempt and answers its timeout: what remains of the deadline when shorter.
      def begin_attempt
        @attempts += 1
        @deadline.nil? ? @timeout : [@timeout, @deadline - @clock.now].min
      end

      # How long to wait before the next attempt, or nil when the failure is final.
      def wait_after(error)
        return nil if @attempts > @max_retries || !Retry.retryable?(error)

        base = [BACKOFF_CAP, BACKOFF_BASE * (2**(@attempts - 1))].min
        wait = (base / 2) + (@clock.random * (base / 2))
        after = error.is_a?(HttpError) ? error.retry_after : nil
        wait = [wait, after.to_f].max unless after.nil?
        wait > MAX_RETRY_AFTER_WAIT || wait >= @deadline - @clock.now ? nil : wait
      end

      def expired?
        !@deadline.nil? && @deadline - @clock.now <= 0
      end

      # Runs the attempt block until it answers or a failure is final, which reports the attempts.
      def drive
        loop do
          begin
            return yield(begin_attempt)
          rescue Error => e
            e.attempts = @attempts
            wait = wait_after(e)
            raise if wait.nil?

            @clock.sleep(wait)
            raise if expired?
          end
        end
      end
    end

    def self.retryable?(error)
      return true if error.is_a?(NetworkError)

      error.is_a?(HttpError) && (error.status == 429 || error.status >= 500) && !error.no_retry
    end
  end
end
