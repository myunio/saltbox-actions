module Saltbox
  module Actions
    module Adapters
      module Features
        # Checks an action's `feature` with the app's own code: the callable
        # in config.feature_check, given the key and the action, answers
        # whether it is on. While it is off the actions list leaves the
        # action out, and running it raises what config.feature_refusal
        # gives: not_found unless the app names its own refusal. An app that
        # gates actions on something other than a feature flag, such as the
        # modules a tenant's contract covers, checks it here.
        #
        # @example config/initializers/saltbox_actions.rb
        #   config.adapters = [:pundit, :acts_as_tenant, :callable]
        #   config.feature_check = ->(key, action) { action.current_tenant.plan.includes?(key) }
        #   config.feature_refusal = PlanRequired
        #
        # @example A refusal for some keys only: nil leaves the rest not_found
        #   config.feature_refusal = ->(key, action) { PlanRequired.new(key) if Plan.key?(key) }
        module Callable
          # @param key [String]
          # @param action [Saltbox::Actions::Base] the action, built for the caller
          # @return [Boolean]
          # @raise [ArgumentError] when config.feature_check is not set
          def self.enabled?(key, action)
            check = Actions.config.feature_check or
              raise ArgumentError, "config.adapters declares :callable, but config.feature_check is not set: " \
                "set it to ->(key, action) { ... } in config/initializers/saltbox_actions.rb"
            check.call(key, action) ? true : false
          end

          # What running an action whose feature is off raises.
          #
          # @param key [String]
          # @param action [Saltbox::Actions::Base]
          # @return [Exception] the app's refusal, else Error::NotFound
          def self.refusal(key, action)
            refusal = Actions.config.feature_refusal
            refusal = refusal.call(key, action) if refusal.respond_to?(:call)
            case refusal
            when nil then Error::NotFound.new
            when Class then refusal.new(key)
            when Exception then refusal
            else
              raise ArgumentError, "config.feature_refusal gave #{refusal.inspect} for #{key.inspect}: " \
                "give an exception class, an exception, or nil for not_found"
            end
          end
        end
      end
    end
  end
end
