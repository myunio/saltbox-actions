module Saltbox
  module Actions
    # The folders actions load from, the way I18n.load_path lists locale
    # files: the app's own app/actions, then any folder an engine adds in an
    # initializer.
    #
    # A folder may name a namespace for its actions' public names. It takes
    # the place of an isolated engine's module, so an engine can choose the
    # word agents and scripts see, or keep it when the module is renamed.
    # It is for isolated engines (isolate_namespace): a model in an engine
    # that is not isolated keeps its module in its name, so the namespace
    # would be added to it (list_billing_billing_invoices).
    #
    # @example An engine's actions, named list_billing_invoices
    #   module Billing
    #     class Engine < ::Rails::Engine
    #       isolate_namespace Billing
    #
    #       initializer "billing.actions" do
    #         Saltbox::Actions.config.action_paths.add(root.join("app/actions"), namespace: "billing")
    #       end
    #     end
    #   end
    class ActionPaths
      include Enumerable

      # One folder: its path (relative to Rails.root, or absolute), the
      # namespace its actions' names take, if any, and the Zeitwerk loader
      # that manages it, when that is not one of Rails.autoloaders.
      # @api private
      Path = Data.define(:path, :namespace, :loader) do
        # @param path [String, Pathname]
        # @param namespace [String, nil]
        # @param loader [Zeitwerk::Loader, nil]
        def initialize(path:, namespace: nil, loader: nil) = super

        # @return [Pathname] the folder's full path, the same however it was spelled
        def root = Rails.root.join(path.to_s).cleanpath

        # @param file [String]
        # @return [Boolean] whether the file is inside the folder
        def covers?(file) = file.to_s.start_with?("#{root}/")
      end

      NAMESPACE = /\A[a-z][a-z0-9_]*\z/

      # @param paths [Enumerable<String, Pathname, Path>]
      def initialize(paths = [])
        @paths = []
        paths.each { |path| path.is_a?(Path) ? @paths << path : add(path) }
      end

      # @param path [String, Pathname] relative to Rails.root, or absolute
      # @param namespace [String, Symbol, nil] the word in its actions' names
      #   in place of an isolated engine's module: list_billing_invoices
      # @param loader [Zeitwerk::Loader, nil] the loader that manages the
      #   folder, for one outside Rails.autoloaders, such as a gem's own
      # @return [self]
      # @raise [ArgumentError] for a namespace that cannot be part of a name
      def add(path, namespace: nil, loader: nil)
        namespace = namespace&.to_s
        if namespace && !namespace.match?(NAMESPACE)
          raise ArgumentError, "Action path namespace #{namespace.inspect} must be lowercase letters, digits and underscores"
        end
        added = Path.new(path:, namespace:, loader:)
        @paths.reject! { same_folder?(it, added) }
        @paths << added
        self
      end

      # @param path [String, Pathname]
      # @return [self]
      def <<(path) = add(path)

      # @yieldparam path [Path]
      def each(&) = @paths.each(&)

      # @param file [String]
      # @return [Path, nil] the folder holding the file, the deepest when folders nest
      # @api private
      def for(file) = select { it.covers?(file) }.max_by { it.root.to_s.length }

      # The loader a folder names, for a file or folder inside it or the
      # folder itself. A folder nested inside another, added without a
      # loader, takes the outer folder's.
      #
      # @param file [String, Pathname]
      # @return [Zeitwerk::Loader, nil] the deepest named loader, nil when no folder names one
      # @api private
      def loader_for(file)
        select { it.loader && (it.covers?(file) || it.root.to_s == file.to_s) }.max_by { it.root.to_s.length }&.loader
      end

      # @param file [String] a file inside one of the folders
      # @return [Pathname] its path inside its folder: events/update_action.rb
      # @api private
      def relative(file) = Pathname(file).relative_path_from(self.for(file).root)

      # @param action [Class]
      # @return [String, nil] the namespace of the folder its file is in
      # @api private
      def namespace_for(action)
        file = action.name && Object.const_source_location(action.name)&.first
        file && self.for(file)&.namespace
      rescue NameError
        nil
      end

      # @return [String] the folders, for messages
      def to_s = map { it.path.to_s }.join(", ")

      private

      # Whether two entries name one folder, however each was spelled: a
      # relative path and its absolute form are one folder once Rails.root
      # is known.
      #
      # @param one [Path]
      # @param other [Path]
      # @return [Boolean]
      def same_folder?(one, other)
        return true if one.path.to_s == other.path.to_s
        return false unless defined?(Rails.root) && Rails.root
        one.root == other.root
      end
    end
  end
end
