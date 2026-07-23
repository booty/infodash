# frozen_string_literal: true

require "json"
require "roda"

# Explicit requires are the modular monolith's load map. An autoloader could
# infer constants, but visible ordering avoids another runtime convention in a
# small codebase. Architecture rationale: docs/decisions/001-modular-monolith.md.
require_relative "infodash/api"
require_relative "infodash/clock"
require_relative "infodash/config/errors"
require_relative "infodash/config/validator"
require_relative "infodash/config/loader"
require_relative "infodash/config/reconciler"
require_relative "infodash/database"
require_relative "infodash/repositories/json_codec"
require_relative "infodash/repositories/profile_repository"
require_relative "infodash/repositories/source_repository"
require_relative "infodash/repositories/token_repository"
require_relative "infodash/repositories/source_runtime_repository"
require_relative "infodash/repositories/attempt_repository"
require_relative "infodash/jobs/job"
require_relative "infodash/jobs/queue"
require_relative "infodash/jobs/retry_policy"
require_relative "infodash/jobs/scheduler"
require_relative "infodash/jobs/handler_registry"
require_relative "infodash/jobs/worker_pool"
require_relative "infodash/sources/registry"
require_relative "infodash/diagnostics/redactor"
require_relative "infodash/diagnostics/attempt_recorder"
require_relative "infodash/auth/token_verifier"
require_relative "infodash/auth/policy"
require_relative "infodash/runtime"
require_relative "infodash/boot"
