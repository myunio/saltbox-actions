module Saltbox
  module Actions
    # Decides which actions a caller sees in the actions list, and what each
    # entry says. An action whose policy is missing is never listed
    # (Authorization#policy_missing?). Otherwise it is listed only when all
    # four hold:
    # - the action's feature is on for the caller, and the caller's tenant
    #   has its entitlement;
    # - the connection's access reaches it (Caller#access);
    # - the token has the scope the action needs;
    # - the person holds the permissions it declares, or, declaring none, the policy allows their role;
    #   an action with no model has no policy, so under an adapter it must declare them
    #   (Authorization::Policies#permission_problems).
    # Permission on the specific record is checked again when the action runs.
    # @api private
    module Catalog
      extend ActiveSupport::Concern

      class_methods do
        # Whether the action is there for the caller: its feature is on, and
        # the caller's tenant has its entitlement. A feature is always on
        # unless a feature adapter is declared, when Flipper is asked for the
        # action's flipper_actors (:flipper) or the app's
        # config.feature_check for the action (:callable). An entitlement is
        # the app's config.entitlement_check's to answer. Asked inside the
        # caller's set-up, so its tenant is set.
        #
        # @param caller [Caller]
        # @return [Boolean] whether the action is there for the caller, or declares neither
        # @api public
        def enabled_for?(caller) = (feature.nil? && entitlement.nil?) || new(current_caller: caller).send(:unavailable).nil?

        # What running the action raises when it is not there for the
        # caller: for its feature, the :callable adapter's
        # config.feature_refusal, else not_found; for its entitlement, the
        # app's config.entitlement_refusal, else entitlement_required.
        #
        # @param caller [Caller]
        # @return [Exception, nil] nil when the action is there for the caller
        # @api private
        def refusal_for(caller)
          return if feature.nil? && entitlement.nil?
          action = new(current_caller: caller)
          gate, key = action.send(:unavailable)
          return unless gate
          (gate == :feature) ? action.send(:feature_refusal, key) : action.send(:entitlement_refusal, key)
        end

        # The permission keys a caller's person holds, for actions that
        # declare `permission`. None by default: the app's base class defines
        # it.
        #
        # @param _caller [Caller]
        # @return [Array<String>]
        # @api public
        #
        # @example
        #   def self.permissions_held(caller) = caller.user.permission_keys
        def permissions_held(_caller) = []

        # @param caller [Caller]
        # @return [Boolean] whether the actions list shows it to this caller: its policy exists, and all four checks above
        # @api public
        def listed_for?(caller)
          !policy_missing? && enabled_for?(caller) && caller.reaches?(self) && caller.includes_scope?(required_scope) && permitted_for?(caller)
        end

        # Whether the person may use the action at all: they hold every
        # permission it declares, or, when it declares none, the adapter's
        # permitted? (the policy's role question) allows it.
        #
        # @param caller [Caller]
        # @return [Boolean]
        # @api public
        def permitted_for?(caller)
          return permitted?(caller.user) if permissions.nil?
          permissions_met?(permissions_held(caller))
        end

        # Whether this caller may also run it. A listed action can still be
        # closed to an agent by its `agents` declaration (see
        # Caller#agent_allowed?).
        #
        # @param caller [Caller]
        # @return [Boolean]
        # @api public
        def runnable_for?(caller) = listed_for?(caller) && caller.agent_allowed?(self)

        # @return [String] the token scope it needs: the read scope for a read, the write scope for anything else
        # @api public
        def required_scope = Actions.config.scope_for(kind)

        # @param caller [Caller, nil] whose entry in the actions list; nil for config/actions.json
        # @param input [Schema::Input] the input it lists
        # @return [Hash] the action's entry in the actions list and in config/actions.json
        # @api private
        def definition(caller = nil, input: input(caller))
          {"name" => action_name, "title" => title, "description" => description, "area" => area,
           "kind" => kind.to_s, "idempotent" => idempotent?, "required_scope" => required_scope, "agents" => agents.to_s,
           "permissions" => permissions&.grep(String), "permissions_any_of" => permissions&.grep(Array)&.presence,
           "featured" => featured?, "cli" => {"command" => cli_command, "aliases" => declared_cli&.fetch(:aliases)&.presence, "args" => cli_args}.compact,
           "summary" => summary&.names, "input_schema" => input.schema,
           "output_schema" => summarizes_list? ? summary_output_schema : output_schema}.compact
        end

        # Tells an agent what a list action sends back, and where to find
        # the rest: "Returns each event's id and title. Call show_event with
        # its id for the rest."
        #
        # @return [String, nil] nil for an action that does not send summaries
        # @api private
        def summary_note
          return unless summarizes_list?
          note = "Returns each #{model.model_name.human.downcase}'s #{summary.names.to_sentence}."
          show = Registry.find("show_#{name_noun(plural: false)}")
          show ? "#{note} Call #{show.action_name} with its id for the rest." : note
        end

        # The JSON Schema of the body a list action renders for agents, in the
        # configured result format: its records' summaries, typed from the
        # model's columns, and the meta. Screens get the view, which `output_schema`
        # describes.
        #
        # @return [Hash, nil] nil for an action that does not send summaries
        # @api public
        def summary_output_schema
          return unless summarizes_list?
          item = {"type" => "object", "properties" => summary.names.to_h { [it, summary_field_schema(it)] },
                  "required" => summary.names, "additionalProperties" => false}
          records = {"type" => "object", "properties" => {model.model_name.plural => {"type" => "array", "items" => item}},
                     "required" => [model.model_name.plural]}
          return records if Actions.config.result_format == :envelope
          {"type" => "object", "properties" => {"data" => records, "meta" => {"type" => "object"}}, "required" => ["data"]}
        end

        # @return [Array<String>] the CLI command's positional arguments: the declared ones,
        #   otherwise id when the action works on one record
        # @api private
        def cli_args = declared_cli&.fetch(:args) || (takes_id? ? ["id"] : [])

        private

        # A column's type as its value's as_json sends it, or any plain value
        # for a method or a computed field. A decimal is sent as text, which
        # keeps every digit, and a time column as a full timestamp.
        def summary_field_schema(name)
          column = model.columns_hash[name] unless summary.fields[name]
          return Summary::PLAIN_SCHEMA unless column
          type = model.type_for_attribute(name).type
          schema = if model.defined_enums.key?(name) || type == :time
            {"type" => "string"}
          elsif type == :decimal
            {"type" => %w[number string]}
          else
            Schema::COLUMN_TYPES.fetch(type) { return Summary::PLAIN_SCHEMA }
          end
          column.null ? Schema.nullable(schema) : schema
        end
      end
    end
  end
end
