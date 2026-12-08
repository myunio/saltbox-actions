module Saltbox
  module Actions
    # A refusal every surface reports the same way: a code, an HTTP status and
    # a message written for a person or a model. Field errors are keyed by
    # input name. Anything else an action raises is a bug and becomes a 500.
    #
    # Each subclass sets its HTTP status and default message. Its code is its
    # class name in snake_case (Forbidden gives forbidden), unless a code is
    # passed in. A default message may name the app as %{app}.
    class Error < StandardError
      class_attribute :default_status, default: :bad_request, instance_writer: false
      class_attribute :default_message, default: "Something went wrong", instance_writer: false
      # Codes whose name differs in the :type error format (Configuration#error_format).
      # @api private
      TYPES = {"validation_failed" => "validation_error"}.freeze

      # @return [Hash{String=>Array<String>}, nil] field errors by input name
      attr_reader :errors
      # @return [Hash, nil] facts about the refusal a caller can act on, such as the area it needs
      attr_reader :details

      # @param message [String, nil] what went wrong and what to do
      # @param code [Symbol, String, nil] the error code callers see; the class's code when nil
      # @param status [Symbol, Integer, nil] the HTTP status; the class's default_status when nil
      # @param errors [Hash, nil] field errors keyed by input name
      # @param details [Hash, nil] facts about the refusal a caller can act on
      #
      # @example
      #   raise ApplicationAction::Error.new("Published events are locked and cannot be edited",
      #     code: :event_locked, status: :unprocessable_content)
      def initialize(message = nil, code: nil, status: nil, errors: nil, details: nil)
        @code = code&.to_s
        @status = status
        @errors = errors
        @details = details
        super(message || format(default_message, app: Actions.config.app_name))
      end

      # @return [String] this error class's default code: its name in snake_case
      def self.code = name.demodulize.underscore
      # @return [String] the error code callers see
      def code = @code || self.class.code
      # @return [Symbol, Integer] the HTTP status
      def status = @status || default_status

      # @return [String] the error's name in the :type format: its code, or validation_error for validation_failed
      def type = TYPES.fetch(code, code)

      # The body every surface sends. By default {error: {code, message,
      # errors, details}}. With Configuration#error_format :type it is
      # {error: {type, message, details}}, with the fields that have errors
      # listed in details.fields.
      #
      # @return [Hash]
      def as_json(*)
        return {"error" => {"code" => code, "message" => message, "errors" => errors, "details" => details}.compact} unless Actions.config.error_format == :type
        details = errors.present? ? (self.details || {}).stringify_keys.merge("fields" => errors.keys) : self.details
        {"error" => {"type" => type, "message" => message, "details" => details}.compact}
      end

      # No valid credential, on every surface.
      class Unauthorized < Error
        self.default_status = :unauthorized
        self.default_message = "Sign in to %{app}, or send a valid bearer token."
      end

      # The person lacks the right, on every surface.
      class Forbidden < Error
        self.default_status = :forbidden
        self.default_message = "You don't have permission to do this."
      end

      # The caller's tenant lacks the entitlement the action declares
      # (Declarations#entitlement). What running such an action raises
      # unless the app sets config.entitlement_refusal. Its details name the
      # entitlement.
      class EntitlementRequired < Forbidden
        self.default_message = "Your plan doesn't include this."
      end

      # The caller sent fields of the action's model they may not set,
      # whether their input schema leaves them out or the policy refuses
      # them for the record. It keeps Forbidden's code. The words are the
      # app's actions.errors.forbidden_fields ("You can't change
      # %{fields}.") and, for each field, actions.errors.forbidden_field
      # ("you can't change this"). An app that words it from its own data
      # rescues it and raises its own.
      #
      # @example Naming the person's roles
      #   rescue_from Error::ForbiddenFields do |error|
      #     raise Error::ForbiddenFields.new("Your role can't change #{error.fields.to_sentence}.", fields: error.fields)
      #   end
      class ForbiddenFields < Forbidden
        # @return [String]
        def self.code = Forbidden.code

        # @return [Array<String>] each field sent that the caller may not set
        attr_reader :fields

        # @param message [String, nil] the refusal; actions.errors.forbidden_fields by default
        # @param fields [Array<String>]
        # @param options [Hash] as Error#initialize
        def initialize(message = nil, fields:, **options)
          @fields = fields
          message ||= I18n.t("actions.errors.forbidden_fields", fields: fields.to_sentence, default: "You can't change %{fields}.")
          field = I18n.t("actions.errors.forbidden_field", default: "you can't change this")
          super(message, errors: fields.index_with { [field] }, **options)
        end
      end

      # An agent asked for an action only a person may take.
      class HumanRequired < Error
        self.default_status = :forbidden
        self.default_message = "Only a person can do this, in %{app}."
      end

      # An agent asked for a :confirm action, Configuration#enforce_confirm is
      # on, and the person has not approved it (the :approvals adapter).
      #
      # It may carry the request the person is asked to approve, unsaved,
      # such as an Adapters::Confirmation::Approvals record: Invocation saves
      # it once the call's writes have rolled back.
      class ConfirmationRequired < Error
        self.default_status = :forbidden
        self.default_message = "The person must approve this in %{app} before it runs."

        # @return [#save!, nil] the request to approve, saved by Invocation if it is new
        attr_reader :request

        # @param message [String, nil]
        # @param request [#save!, #new_record?, nil] the request to approve
        # @param options [Hash] as Error#initialize
        def initialize(message = nil, request: nil, **options)
          @request = request
          super(message, **options)
        end
      end

      # A read-only connection asked for a change, or a connection's access
      # does not reach the action.
      class InsufficientScope < Error
        self.default_status = :forbidden
        self.default_message = "This connection can only read. Reconnect and allow changes to use this action."
      end

      # The connection's access (Caller#access) does not reach the action.
      # It keeps InsufficientScope's code and status, and names the action,
      # its area and the level it needs. An app that keeps the refusal, or
      # asks the person, rescues it and raises its own.
      #
      # @example
      #   rescue_from Error::OutsideAccess, with: :ask_for_access
      class OutsideAccess < InsufficientScope
        self.default_message = "This connection's access does not reach this action."

        # @return [String]
        def self.code = InsufficientScope.code

        # @return [Class] the action refused
        attr_reader :action

        # @param action [Class]
        # @param message [String, nil]
        # @param options [Hash] as Error#initialize
        def initialize(message = nil, action:, **options)
          @action = action
          super(message, details: {"area" => area, "needs" => needs}.compact, **options)
        end

        # @return [String, nil] the action's area
        def area = action.area

        # @return [String] the level of access it needs: read for a read, change for anything else
        def needs = (action.kind == :read) ? "read" : "change"
      end

      # Also the answer for a record the person may not see, so its existence
      # never shows.
      class NotFound < Error
        self.default_status = :not_found
        self.default_message = "Not found."
      end

      # No action has the requested name.
      class UnknownAction < Error
        self.default_status = :not_found

        # @param name [String]
        def initialize(name)
          super("No action is called #{name}. List actions at /api/v1/actions, or use find_action.")
        end
      end

      # The arguments or request body are not valid.
      class ValidationFailed < Error
        self.default_status = :unprocessable_content
        self.default_message = "The arguments are not valid."

        # A failed result object as a refusal, with the result's errors
        # joined as the message. Errors given by field, as a Hash, keep their
        # fields, so a form can show each on its input; so do the field
        # errors passed in, such as a service's {"payments.1.amount" => [...]}.
        # Raised inside a change, it rolls back everything the action wrote.
        #
        # @param result [#errors] a failure, whose errors are strings, or
        #   strings by field
        # @param errors [Hash{String => Array<String>}, nil] errors by field
        #   to carry, in place of a Hash failure's own
        # @return [ValidationFailed]
        #
        # @example
        #   failure = Struct.new(:errors).new({reason: ["Reason is required"]})
        #   Error::ValidationFailed.from_result(failure).errors # => {"reason" => ["Reason is required"]}
        def self.from_result(result, errors: nil)
          messages = result.errors
          if messages.is_a?(Hash)
            errors ||= messages
            messages = messages.values.flatten
          end
          new(Array(messages).join("; ").presence, errors: errors&.to_h { |field, list| [field.to_s, Array(list)] }.presence)
        end

        # The refusal for an action's or a record's validation errors: the
        # full messages, in the person's language, and the errors by field,
        # without the field's name, as a record's errors.as_json gives them
        # ({"title" => ["can't be blank"]}). A screen adds them back to its
        # record with errors.add(field, message).
        #
        # @param errors [ActiveModel::Errors]
        # @param fallback [String, nil] the message when there are none to list
        # @return [ValidationFailed]
        def self.for(errors, fallback: nil)
          new(errors.full_messages.to_sentence.presence || fallback, errors: errors.to_hash.transform_keys(&:to_s).presence)
        end
      end

      # A record cannot be deleted while others depend on it (Active Record's
      # DeleteRestrictionError, from `dependent: :restrict_with_exception`).
      class InUse < Error
        self.default_status = :unprocessable_content
        self.default_message = "Something else still uses this, so it can't be deleted."
      end
    end

    # #perform never called authorize, under an adapter with no check of its own.
    class AuthorizationNotPerformedError < StandardError; end

    # #perform never called policy_scope, under an adapter with no check of its own.
    class PolicyScopingNotPerformedError < StandardError; end
  end
end
