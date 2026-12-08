RSpec.describe Saltbox::Actions::Registry do
  def action(name, &body)
    Class.new(ApplicationAction) do
      define_singleton_method(:name) { name }
      class_eval(&body) if body
    end
  end

  def problems(klass) = described_class.problems(klass)

  it "loads every action under app/actions, sorted, with unique names" do
    expect(described_class.actions.map(&:action_name)).to eq(%w[cancel_event count_events create_event delete_event list_billing_events list_billing_invoices list_events
      postpone_event show_event show_event_notes update_event whoami])
  end

  it "takes an application_action.rb in any folder, such as a back office's base class, as shared code" do
    Dir.mktmpdir do |root|
      %w[admin/application_action.rb admin/application_action/scoping.rb admin/events/list_action.rb].each do |file|
        FileUtils.mkdir_p(File.dirname(File.join(root, file)))
        FileUtils.touch(File.join(root, file))
      end
      with_settings(action_paths: [root]) do
        expect(described_class.action_files).to eq([File.join(root, "admin/events/list_action.rb")])
      end
    end
  end

  # A folder of its own holding one action file, managed by a loader of its
  # own, as a gem's actions are.
  def with_own_loader(file = "probe_action.rb", source = "class ProbeAction < ApplicationAction\n  kind :read\nend\n")
    Dir.mktmpdir do |dir|
      root = File.realpath(dir)
      path = File.join(root, file)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, source)
      loader = Zeitwerk::Loader.new
      loader.enable_reloading
      loader.push_dir(root)
      loader.setup
      yield root, path, loader
    ensure
      loader&.unload
      loader&.unregister
    end
  end

  it "finds a file's action through the loader its folder names, and refuses a file no autoloader manages" do
    with_own_loader do |root, path, loader|
      with_settings(action_paths: Saltbox::Actions::ActionPaths.new(["app/actions"]).add(root, loader:)) do
        expect(described_class.action_at(path)).to equal(ProbeAction)
      end
      with_settings(action_paths: ["app/actions", root]) do
        expect { described_class.action_at(path) }.to raise_error(ArgumentError, /probe_action\.rb must define an action, and no autoloader manages it/)
      end
    end
  end

  it "eager loads a folder through the loader it names when the folder may hold other files" do
    with_own_loader do |root, _path, loader|
      with_settings(strict_action_paths: false, action_paths: Saltbox::Actions::ActionPaths.new(["app/actions"]).add(root, loader:)) do
        expect(described_class.descendants).to include(ProbeAction)
      end
    end
  end

  it "takes a folder added again by its absolute path, with its loader, in place of its relative entry" do
    with_own_loader do |root, path, loader|
      relative = Pathname(root).relative_path_from(Rails.root).to_s
      paths = Saltbox::Actions::ActionPaths.new(["app/actions", relative]).add(root, loader:)
      expect(paths.count).to eq(2)
      with_settings(action_paths: paths) do
        expect(described_class.action_at(path)).to equal(ProbeAction)
      end
    end
  end

  it "reads a file in a folder nested inside another through the outer folder's loader" do
    with_own_loader("inner/probe_action.rb", "module Inner\n  class ProbeAction < ApplicationAction\n    kind :read\n  end\nend\n") do |root, path, loader|
      paths = Saltbox::Actions::ActionPaths.new(["app/actions"]).add(root, loader:).add(File.join(root, "inner"), namespace: "inner")
      with_settings(action_paths: paths) do
        expect(described_class.action_at(path)).to equal(Inner::ProbeAction)
      end
    end
  end

  it "finds the actions as the base class's subclasses when the folder holds other files too" do
    with_settings(strict_action_paths: false) do
      described_class.reset!
      expect(described_class.actions).to include(Events::UpdateAction, Reports::CountEventsAction, WhoamiAction)
    ensure
      described_class.reset!
    end
  end

  it "finds an action other actions inherit from, as it does in strict folders, leaving out only the base class's own files" do
    parent = action("Events::ArchiveAction") {
      kind :change
      policy_rule :update?
    }
    child = Class.new(parent) { define_singleton_method(:name) { "Events::ArchiveAllAction" } }
    shared = action("Events::ApplicationAction") { kind :read }
    root = Rails.root.join("app/actions")
    files = {parent => "events/archive_action.rb", child => "events/archive_all_action.rb", shared => "events/application_action.rb"}
    allow(described_class).to receive(:named_descendants).and_return(files.keys)
    allow(described_class).to receive(:source) { |action| files[action]&.then { root.join(it).to_s } }
    with_settings(strict_action_paths: false) do
      expect(described_class.descendants).to eq([parent, child])
    end
  end

  it "refuses a Rails verb, naming the one to use" do
    expect(problems(action("Events::DestroyAction"))).to eq(["destroy is spelled delete in actions: rename it Events::DeleteAction"])
  end

  it "refuses a kind on a verb whose kind is known, and an unknown verb with none" do
    expect(problems(action("Events::DeleteAction") { kind :change })).to include(/its kind is destructive: remove kind/)
    expect(problems(action("Events::ArchiveAction") { policy_rule :update? })).to include(/declare kind .* or add it with define_verb/)
  end

  it "takes the agents rule from the verb, and refuses a destructive action agents may run without asking" do
    expect(problems(action("Events::ShowAction"))).to be_empty
    expect(problems(action("Events::DeleteAction") { agents :allowed })).to include(/never agents :allowed/)
  end

  it "refuses an action inside its model's namespace, naming the plural one" do
    expect(problems(action("Event::ShowAction")))
      .to eq(["Event is a model: name its actions like controllers, in the plural namespace: Events::ShowAction in events/show_action.rb"])
  end

  it "refuses an attribute named like the member record's reader" do
    expect(problems(action("Events::ShowAction") { attribute :event, :string }))
      .to include("attribute event has the name of the reader for the event it works on: rename the attribute")
  end

  it "refuses a model whose record reader would replace a method every action has" do
    stub_const("Result", Class.new(ActiveRecord::Base) { self.table_name = "events" })
    expect(problems(action("Results::ShowAction")))
      .to include(a_string_starting_with("Saltbox::Actions::Rendering#result is a method every action has"))
  end

  it "gives a User member action its user reader, beside current_user, the person running it" do
    stub_const("User", Class.new(ActiveRecord::Base) { self.table_name = "events" })
    show = action("Users::ShowAction")
    expect(show.record_reader_conflict).to be_nil
    expect(problems(show)).not_to include(a_string_matching(/method every action has/))
    show.define_record_reader
    expect(show.instance_method(:user).owner).to be_a(Saltbox::Actions::Base::RecordReader)
    expect(show.instance_method(:current_user).owner).to eq(Saltbox::Actions::Base)
  end

  it "takes the record's id as a cli argument of an action that declares attribute :id" do
    archive = action("Events::ArchiveAction") do
      kind :change
      attribute :id
      policy_rule :update?
      cli "events archive", args: [:id]
    end
    expect(archive.declared_cli).to include(args: ["id"])
  end

  it "refuses a validation of a model field, which is not an attribute of the action" do
    expect(problems(action("Events::UpdateAction") { validates :title, presence: true }))
      .to include("validates title, which is not an attribute: the model's own validations check its fields, or declare it with attribute")
  end

  it "refuses validations whose schema would promise what they refuse" do
    expect(problems(action("Events::ExportAction") {
      attribute :format, :string
      validates :format, inclusion: {in: %i[csv json]}
      attribute :archived, :boolean
      validates :archived, presence: true
    })).to include("format is a string, and its inclusion lists symbols, so every value is refused: list strings",
      "archived is a boolean, and presence refuses false: validate inclusion: {in: [true, false]}")
  end

  it "refuses accepts under a policy that says which fields a person may set, and on an action with no model" do
    expect(problems(action("Events::UpdateAction") { accepts :title }))
      .to include("EventPolicy#permitted_attributes says which fields a person may set: remove accepts, so the policy is the one list")
    expect(problems(action("SummariseAction") {
      kind :read
      accepts :title
    })).to include("accepts names fields of the action's model, and it has none: declare model, or remove accepts")
  end

  it "refuses a longer name that names no policy rule, and a rule the policy lacks" do
    expect(problems(action("Events::ShowTotalsAction"))).to eq(["show totals says more than show: name the policy rule, policy_rule :show? or another"])
    expect(problems(action("Events::ArchiveAction") {
      kind :change
      policy_rule :archive?
    }))
      .to include("EventPolicy#archive? is missing: add it, or name another with policy_rule")
  end

  it "refuses an action under a name that is not a model, or whose model has no area" do
    expect(problems(action("Reports::ShowAction"))).to eq(["Reports names no model (Report is not one): declare model, or move the action"])
    stub_const("Venue", Class.new(ApplicationRecord) { self.table_name = "events" })
    stub_const("VenuePolicy", Class.new(EventPolicy))
    expect(problems(action("Venues::ShowAction"))).to include("no area maps Venue: add it to the app's areas")
  end

  it "names a namespace that is not a model before sorting by name, which needs the model" do
    stub_const("Admin::Customers", Module.new)
    stray = action("Admin::Customers::ExportAction")
    allow(described_class).to receive(:descendants).and_return([stray, Events::ListAction])
    with_settings(strict_action_paths: false) do
      described_class.reset!
      expect { described_class.actions }.to raise_error(ArgumentError, "Admin::Customers::ExportAction: Admin::Customers names no model (Admin::Customer is not one): declare model, or move the action")
    ensure
      described_class.reset!
    end
  end

  it "refuses an action with no model that declares no permission, which no policy would keep out of the actions list" do
    tally = action("TallyEventsAction") { kind :read }
    expect(described_class.problems(tally, declared_only: true))
      .to eq(["it has no model, so no policy says who may see it: declare permission with the keys it needs, or permission :everyone"])
    expect { described_class.validate!([tally]) }.to raise_error(ArgumentError, /TallyEventsAction: it has no model/)
    tally.permission :everyone
    expect(described_class.problems(tally, declared_only: true)).to be_empty
  end

  it "names both classes when two actions share a name" do
    upcoming = action("Events::ListUpcomingAction") {
      action_name "list_events"
      kind :read
      model Event
      policy_rule :index?
    }
    expect { described_class.validate!([upcoming, Events::ListAction]) }
      .to raise_error(ArgumentError, /Action names must be unique: list_events \(Events::ListAction, Events::ListUpcomingAction\)\. To fix: declare action_name/)
  end

  it "refuses a name a tool cannot have: one of the gem's own tools, other characters, or more than 64 characters" do
    named = ->(name) {
      action("Reports::PeekAction") {
        action_name name
        kind :read
        permission :everyone
      }
    }
    expect { described_class.validate!([named.call("find_action")]) }
      .to raise_error(ArgumentError, "Reports::PeekAction: find_action is one of the gem's own tools (find_action, run_read_action, run_change_action, run_destructive_action): declare another action_name")
    expect { described_class.validate!([named.call("run_change_action")]) }.to raise_error(ArgumentError, /run_change_action is one of the gem's own tools/)
    expect { described_class.validate!([named.call("count.events")]) }
      .to raise_error(ArgumentError, "Reports::PeekAction: count.events is not a tool name, which is 1 to 64 letters, digits, _ and -: declare another action_name")
    expect { described_class.validate!([named.call("a" * 65)]) }.to raise_error(ArgumentError, /#{"a" * 65} is not a tool name/)
    expect(described_class.validate!([named.call("a" * 64)])).to be_nil
  end

  it "keeps a back-office action apart from the public one, by its outer namespace" do
    admin = action("Admin::Events::ListAction")
    expect(described_class.validate!([admin, Events::ListAction])).to be_nil
  end

  it "refuses two actions with one CLI command, or an alias that is another's command" do
    tally = action("Events::TallyAction") {
      kind :read
      policy_rule :index?
      cli "events tally", aliases: ["events list"]
    }
    expect { described_class.validate!([tally, Events::ListAction]) }
      .to raise_error(ArgumentError, /CLI commands must be unique: events list \(Events::ListAction, Events::TallyAction\)\. To fix: declare cli/)
  end

  it "versions every definition, and lists the definitions as the catalog file holds them" do
    expect(described_class.version).to match(/\A\h{16}\z/)
    expect(JSON.parse(described_class.catalog_json).pluck("name")).to eq(described_class.actions.map(&:action_name))
  end

  it "lists each action for a caller with whether they may run it" do
    entries = described_class.catalog(as_mcp(manager))
    expect(entries.find { it["name"] == "show_event_notes" }).to be_nil
    expect(entries.find { it["name"] == "delete_event" }).to include("runnable" => true, "agents" => "confirm", "kind" => "destructive")
    expect(described_class.catalog(as_read_only(manager)).pluck("kind").uniq).to eq(["read"])
  end
end
