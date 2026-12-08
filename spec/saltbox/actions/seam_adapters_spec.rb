require "flipper"
require "pagy"

# The adapters that stand in for 1.2's hooks: :flipper for feature_enabled
# and :pagy for paging, and the settings that are gone.
RSpec.describe "The seam's adapters" do
  let(:event) { Event.create!(org_id: 1, title: "AGM") }

  describe ":flipper" do
    let(:beta) do
      Class.new(ApplicationAction) do
        def self.name = "Events::PreviewAction"
        define_verb :preview, kind: :read, on: :member
        feature "event_preview"
        policy_rule :show?
        def perform = render(json: {title: event.title})
      end
    end
    let(:run) { ->(user) { Saltbox::Actions::Invocation.call(action: beta, caller: as_mcp(user), arguments: {id: event.id.to_s}) } }

    around do |example|
      with_settings(adapters: Saltbox::Actions.config.adapters + [:flipper]) { example.run }
    ensure
      Flipper.disable("event_preview")
    end

    it "hides an action whose feature is off, and runs it once Flipper turns it on for the caller's tenant" do
      expect { run.call(manager) }.to be_not_found
      expect(beta).not_to be_listed_for(as_mcp(manager))
      Flipper.enable_actor("event_preview", Org.find_or_create_by!(id: 1))
      expect(run.call(manager).body).to eq("title" => "AGM")
      expect(beta).to be_listed_for(as_mcp(manager))
      expect(beta).not_to be_listed_for(as_mcp(other_org_manager))
    end

    it "asks for the app's own flipper_actors" do
      Flipper.enable_actor("event_preview", Struct.new(:flipper_id).new("Person;#{manager.id}"))
      expect { run.call(manager) }.to be_not_found
      beta.define_method(:flipper_actors) { [Struct.new(:flipper_id).new("Person;#{current_user.id}")] }
      expect(run.call(manager).body).to eq("title" => "AGM")
    end

    it "leaves every feature on without the adapter" do
      with_settings(adapters: Saltbox::Actions.config.adapters - [:flipper]) do
        expect(run.call(manager).body).to eq("title" => "AGM")
      end
    end
  end

  describe ":callable" do
    let(:refused) { Class.new(StandardError) }
    let(:beta) do
      Class.new(ApplicationAction) do
        def self.name = "Events::PreviewAction"
        define_verb :preview, kind: :read, on: :member
        feature "event_preview"
        policy_rule :show?
        def perform = render(json: {title: event.title})
      end
    end
    let(:on) { Set.new }
    let(:asked) { [] }
    let(:check) { ->(key, action) { asked << [key, action.current_tenant&.id] && on.include?(key) } }
    let(:run) { ->(user) { Saltbox::Actions::Invocation.call(action: beta, caller: as_mcp(user), arguments: {id: event.id.to_s}) } }

    around do |example|
      with_settings(adapters: Saltbox::Actions.config.adapters - [:flipper] + [:callable], feature_check: check, feature_refusal: nil) { example.run }
    end

    it "asks the app's feature_check with the key and the action, which knows the caller's tenant" do
      expect { run.call(manager) }.to be_not_found
      expect(asked.uniq).to eq([["event_preview", 1]])
      on << "event_preview"
      expect(run.call(manager).body).to eq("title" => "AGM")
      expect(beta).to be_listed_for(as_mcp(manager))
    end

    it "leaves an action whose feature is off out of the actions list" do
      expect(beta).not_to be_listed_for(as_mcp(manager))
    end

    it "raises the app's feature_refusal class, built with the key, in place of not_found" do
      with_settings(feature_refusal: refused) do
        expect { run.call(manager) }.to raise_error(refused, "event_preview")
      end
    end

    it "takes a callable refusal that chooses by key, nil leaving the key not_found" do
      with_settings(feature_refusal: ->(key, _action) { refused.new("no #{key}") if key == "event_preview" }) do
        expect { run.call(manager) }.to raise_error(refused, "no event_preview")
      end
      with_settings(feature_refusal: ->(_key, _action) {}) do
        expect { run.call(manager) }.to be_not_found
      end
    end

    it "takes a callable refusal that gives an exception class, built with the key" do
      with_settings(feature_refusal: ->(_key, _action) { refused }) do
        expect { run.call(manager) }.to raise_error(refused, "event_preview")
      end
    end

    it "reports a gem error as the refusal, with its code and status, on every surface" do
      forbidden = Saltbox::Actions::Error::Forbidden.new("Not on your plan.", code: :plan_required, details: {feature: "event_preview"})
      with_settings(feature_refusal: ->(_key, _action) { forbidden }) do
        expect { run.call(manager) }.to raise_error(Saltbox::Actions::Error::Forbidden) { |error|
          expect(error).to have_attributes(code: "plan_required", status: :forbidden, details: {feature: "event_preview"})
        }
      end
    end

    it "raises the refusal itself while the caller is handling another error, not what that error's handler gives" do
      with_settings(feature_refusal: refused) do
        attempt = lambda do
          raise ActiveRecord::RecordNotFound
        rescue ActiveRecord::RecordNotFound
          run.call(manager)
        end
        expect { attempt.call }.to raise_error(refused) { |error| expect(error.cause).to be_nil }
      end
    end

    it "refuses a refusal that gives something other than an exception" do
      with_settings(feature_refusal: ->(_key, _action) { "nope" }) do
        expect { run.call(manager) }.to raise_error(ArgumentError, /config.feature_refusal gave "nope" for "event_preview"/)
      end
    end

    it "names the setting to add when feature_check is missing" do
      with_settings(feature_check: nil) do
        expect { run.call(manager) }.to raise_error(ArgumentError, /config.feature_check is not set/)
      end
    end

    it "refuses settings it cannot call" do
      config = Saltbox::Actions::Configuration.new
      expect { config.feature_check = "event_preview" }.to raise_error(ArgumentError, /config.feature_check takes/)
      expect { config.feature_refusal = :forbidden }.to raise_error(ArgumentError, /config.feature_refusal takes/)
    end
  end

  describe ":pagy" do
    around do |example|
      with_settings(adapters: Saltbox::Actions.config.adapters + [:pagy], list_adapter: nil) { example.run }
    end

    it "takes page_size and max_page_size from Pagy's own settings, unless the app sets them" do
      stub_const("Pagy::OPTIONS", Pagy::OPTIONS.merge(limit: 7, client_limit: 70))
      expect(Saltbox::Actions.config).to have_attributes(page_size: 7, max_page_size: 70)
      adapters = Saltbox::Actions.config.adapters
      with_fresh_config do |config|
        config.adapters = adapters
        config.page_size = 5
        expect(config).to have_attributes(page_size: 5, max_page_size: 70)
        config.adapters = adapters - [:pagy]
        config.page_size = nil
        expect(config).to have_attributes(page_size: 25, max_page_size: 100)
      end
    end

    it "pages a list with Pagy, the list adapter unless the app names its own" do
      expect(Saltbox::Actions.config.list_adapter!).to eq(Saltbox::Actions::Adapters::Lists::Pagy)
      3.times { Event.create!(org_id: 1, title: "Event #{it}") }
      records, pagination = Saltbox::Actions::Adapters::Lists::Pagy.paginate(Event.order(:id), page: 2, page_size: 2)
      expect(records.map(&:title)).to eq(["Event 2"])
      expect(Saltbox::Actions::Adapters::Lists::Pagy.list_meta(pagination, nil))
        .to eq(pagination: {page: 2, page_size: 2, total_items: 3, total_pages: 2, from: 3, to: 3})
    end

    it "asks the app for a table's own methods" do
      expect { Saltbox::Actions::Adapters::Lists::Pagy.filters(Object) }.to raise_error(ArgumentError, /name its list adapter in config.list_adapter/)
    end
  end

  it "keeps no block settings: what an app adds is its base class's" do
    removed = %i[refresh_caller around_invocation check_caller around_perform on_changes on_access_refused
      after_change_commit feature_enabled validate_feature permissions_held schema_user on_forbidden_fields
      map_error error_mappings confirm area_for check_action action_checks check_registry registry_checks]
    expect(removed.select { Saltbox::Actions.config.respond_to?(it) }).to be_empty
    expect { with_fresh_config { |config| config.max_array_items = -> { 5 } } }.to raise_error(ArgumentError, /takes a number, such as 100/)
    expect { with_fresh_config { |config| config.approvals = {user: "User", message: "Ask"} } }.to raise_error(ArgumentError, /message/)
  end
end
