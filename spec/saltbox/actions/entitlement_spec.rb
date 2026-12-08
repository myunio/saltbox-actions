require "flipper"

# An action's entitlement: what the caller's tenant must have bought for the
# action to run, answered by the app's config.entitlement_check.
RSpec.describe "An action's entitlement" do
  let(:event) { Event.create!(org_id: 1, title: "AGM") }
  let(:refused) { Class.new(StandardError) }
  let(:has) { Set.new }
  let(:asked) { [] }
  let(:check) { ->(key, action) { asked << [key, action.current_tenant&.id] && has.include?(key) } }
  let(:recap) do
    Class.new(ApplicationAction) do
      def self.name = "Events::RecapAction"
      define_verb :recap, kind: :read, on: :member
      entitlement :reports
      policy_rule :show?
      def perform = render(json: {title: event.title})
    end
  end
  let(:run) { ->(action) { Saltbox::Actions::Invocation.call(action:, caller: as_mcp(manager), arguments: {id: event.id.to_s}) } }

  around do |example|
    with_settings(entitlement_check: check, entitlement_refusal: nil, entitlement_keys: nil) { example.run }
  end

  it "keeps the key as a string" do
    expect(recap.entitlement).to eq("reports")
  end

  it "asks the app's entitlement_check with the key and the action, which knows the caller's tenant, and runs once the tenant has it" do
    expect { run.call(recap) }.to be_refused.with(:entitlement_required)
    expect(asked.uniq).to eq([["reports", 1]])
    expect(recap).not_to be_listed_for(as_mcp(manager))

    has << "reports"
    expect(run.call(recap).body).to eq("title" => "AGM")
    expect(recap).to be_listed_for(as_mcp(manager))
  end

  it "refuses with entitlement_required, naming the entitlement, by default" do
    expect { run.call(recap) }.to raise_error(Saltbox::Actions::Error::EntitlementRequired) { |error|
      expect(error).to have_attributes(code: "entitlement_required", status: :forbidden, details: {entitlement: "reports"})
    }
  end

  it "raises the app's entitlement_refusal: a class built with the key, or what a callable gives" do
    with_settings(entitlement_refusal: refused) do
      expect { run.call(recap) }.to raise_error(refused, "reports")
    end
    forbidden = Saltbox::Actions::Error::Forbidden.new("Not on your plan.", code: :plan_required)
    with_settings(entitlement_refusal: ->(_key, _action) { forbidden }) do
      expect { run.call(recap) }.to raise_error(forbidden)
    end
    with_settings(entitlement_refusal: ->(_key, _action) { "nope" }) do
      expect { run.call(recap) }.to raise_error(ArgumentError, /config.entitlement_refusal gave "nope" for "reports"/)
    end
  end

  it "raises at run time, naming the setting, when entitlement_check is not set" do
    with_settings(entitlement_check: nil) do
      expect { run.call(recap) }.to raise_error(ArgumentError, /declares entitlement "reports", but config.entitlement_check is not set/)
    end
  end

  it "hides and refuses alike when the app's action base overrides enabled_for?" do
    has << "reports"
    hidden = Class.new(recap) do
      def self.name = "Events::RecapAction"
      def self.enabled_for?(_caller) = false
    end
    expect(hidden).not_to be_listed_for(as_mcp(manager))
    expect { run.call(hidden) }.to be_not_found
  end

  describe "with a feature flag as well" do
    let(:preview) do
      Class.new(ApplicationAction) do
        def self.name = "Events::PreviewAction"
        define_verb :preview, kind: :read, on: :member
        feature "recap_preview"
        entitlement :reports
        policy_rule :show?
        def perform = render(json: {title: event.title})
      end
    end

    around do |example|
      with_settings(adapters: Saltbox::Actions.config.adapters + [:flipper]) { example.run }
    ensure
      Flipper.disable("recap_preview")
    end

    it "checks the flag first: an action not released yet is not found, whatever the tenant has" do
      has << "reports"
      expect { run.call(preview) }.to be_not_found
      expect(asked).to be_empty

      Flipper.enable("recap_preview")
      has.clear
      expect { run.call(preview) }.to be_refused.with(:entitlement_required)

      has << "reports"
      expect(run.call(preview).body).to eq("title" => "AGM")
    end
  end

  describe "the boot check" do
    let(:named) do
      Class.new(ApplicationAction) do
        def self.name = "Reports::PeekAction"
        action_name "peek_reports"
        kind :read
        permission :everyone
        entitlement :reprots
      end
    end

    it "fails an action that declares an entitlement while entitlement_check is not set" do
      with_settings(entitlement_check: nil) do
        expect { Saltbox::Actions::Registry.validate!([named]) }
          .to raise_error(ArgumentError, /Reports::PeekAction: declares entitlement "reprots", and config.entitlement_check is not set/)
      end
    end

    it "fails a key the app's entitlement_keys does not list, and passes one it does" do
      with_settings(entitlement_keys: -> { %i[reports dues] }) do
        expect { Saltbox::Actions::Registry.validate!([named]) }
          .to raise_error(ArgumentError, /Reports::PeekAction: declares entitlement "reprots", which config.entitlement_keys does not list \(dues, reports\)/)
        expect(Saltbox::Actions::Registry.validate!([recap])).to be_nil
      end
    end

    it "fails a configured entitlement_keys that gives nil, rather than skipping the key check" do
      with_settings(entitlement_keys: -> {}) do
        expect { Saltbox::Actions::Registry.validate!([named]) }
          .to raise_error(ArgumentError, /config.entitlement_keys gave nil/)
      end
    end

    it "takes only callables in the settings" do
      config = Saltbox::Actions.config
      expect { config.entitlement_check = "reports" }.to raise_error(ArgumentError, /config.entitlement_check takes/)
      expect { config.entitlement_refusal = :forbidden }.to raise_error(ArgumentError, /config.entitlement_refusal takes/)
      expect { config.entitlement_keys = %w[reports] }.to raise_error(ArgumentError, /config.entitlement_keys takes/)
    end
  end
end
