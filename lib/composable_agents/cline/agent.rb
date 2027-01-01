require 'cline'

module ComposableAgents
  # All agents from this module work with the awesome cline-rb Rubygem
  module Cline
    # Agent implementation that uses an ai-agent's AgentRunner.
    # The conversation of the previous sessions with this agent is automatically given to the prompt rendering
    # strategy as the `previous_sessions_context` input artifact, so that it is rendered like any other input artifact
    # (in-line in the prompt with the MarkdownHeavy strategy, or persisted as a file with the MarkdownHeavyFiles one).
    # This agent publishes the following run information:
    # - usage [Hash] Cumulative usage of the API requests (cost and tokens) made during the run.
    #   This information is published in realtime, as soon as the Cline CLI reports API requests.
    #   Here are the properties it contains:
    #   - cost [Float] Cumulative monetary cost of all API requests of the run.
    #   - input_tokens [Integer] Cumulative number of input tokens of all API requests of the run.
    #   - output_tokens [Integer] Cumulative number of output tokens of all API requests of the run.
    #   - cache_read_tokens [Integer] Cumulative number of tokens read from cache by all API requests of the run.
    #   - cache_write_tokens [Integer] Cumulative number of tokens written to cache by all API requests of the run.
    #   - context_tokens [Integer, nil] Number of context tokens consumed by the last API request of the run.
    #     This property is not cumulative, as each API request contains the full context.
    #   - context_tokens_limit [Integer, nil] Maximum context window limit of the model used, or nil if unknown.
    class Agent < PromptDrivenAgent
      # @!group Public API

      # Initialize a new agent that uses the Cline CLI in a dedicated config
      #
      # @param [Array<Object>] args
      # @param strategy [Module] The prompt rendering strategy
      # @param provider [String] Provider to be used
      # @param model [String] Model to be used
      # @param api_key [String] API key to be used
      # @param configure_provider [#call(provider_settings), nil] Optional block used to configure the provider settings
      #   * Param provider_settings [Cline::Providers::ProviderSettings] Settings that can be tuned for this agent
      # @param configure_global [#call(global_settings), nil] Optional block used to configure the global settings
      #   * Param global_settings [Cline::GlobalSettings] Settings that can be tuned for this agent
      # @param skills [Array<String>] List of skills to allow for this agent
      # @param cli_options [Hash{Symbol => Object}] Task options to give to Cline CLI (see Cline::Cli.COMMANDS)
      # @param trusted_workspaces [Array<String>] Workspace directories to trust in this agent's
      #   dedicated Cline config. Defaults to the current workspace directory (`Dir.pwd`), as agents are meant to
      #   run non-interactively: otherwise the Cline CLI asks the user whether the workspace should be trusted,
      #   which blocks automation. Pass [] to trust no workspace and restore Cline's workspace trust prompt.
      #   Directories are expanded and deduplicated. This only affects the agent's dedicated, ephemeral Cline
      #   config: it never alters the user's global Cline trusted workspaces.
      # @param [Hash{Symbol => Object}] kwargs
      def initialize(
        *args,
        strategy: PromptRenderingStrategy::MarkdownHeavy,
        provider: 'cline',
        model: 'anthropic/claude-sonnet-4.6',
        api_key: ENV.fetch('CLINE_API_KEY', nil),
        configure_provider: nil,
        configure_global: nil,
        skills: [],
        cli_options: {},
        trusted_workspaces: [Dir.pwd],
        **kwargs
      )
        super(*args, strategy:, **kwargs)
        @provider = provider
        @model = model
        @api_key = api_key ? ::Cline::SecretString.new(api_key.dup) : nil
        @configure_provider = configure_provider
        @configure_global = configure_global
        @skills = skills
        @cli_options = cli_options
        @trusted_workspaces = Array(trusted_workspaces)
        @context = []
      end

      # Return the full name of the agent.
      # This method is intended to be overridden by subclasses to give better full names, tailored to the kind of agent.
      # The full name can be used in logs and traces to better identify the agent.
      #
      # @return [String] The agent's full name
      def full_name
        "#{name || 'Unnamed'} (Cline #{@provider}/#{@model})"
      end

      # Execute the agent to generate some output artifacts based on some input artifacts.
      # Also reset the usage statistics accumulated for this run (published realtime in the run info).
      # The conversation from previous sessions with this agent, if any, is given to the prompt rendering strategy
      # as the `previous_sessions_context` input artifact, automatically.
      #
      # @param user_instructions [Object, nil] Instructions for the user prompt, that will be rendered.
      #   The kind of instructions that can be given are defined by the Instructions's constructor (see Instructions#initialize).
      # @param input_artifacts [Hash{Symbol => Object}] The input artifacts content, per artifact name
      # @return [Hash{Symbol => Object}] The output artifacts
      def run(user_instructions: nil, **input_artifacts)
        @usage_by_ts = {}
        super(user_instructions:, **(@context.empty? ? input_artifacts : input_artifacts.merge(previous_sessions_context: @context.dup)))
      end

      # @!group Internal

      # Export the agent state for persistence
      #
      # @return [Object] Serialized state that can be marshalled to JSON
      def export_state
        super.merge(deep_transform_keys(context: @context, &:to_s))
      end

      # Import the agent state from persistence
      #
      # @param state [Object] Serialized state
      def import_state(state)
        super
        @context = deep_transform_keys(state, &:to_sym)[:context] || []
      end

      # Define input artifacts contracts
      #
      # @return [Hash{Symbol => Object}] Set of input artifacts description, per artifact name
      def input_artifacts_contracts
        super.merge(
          previous_sessions_context: {
            description: 'The full conversation from previous sessions with this agent: read it to understand the rationale leading to previous decisions, ' \
              'and build on the work from the session above',
            optional: true
          }
        )
      end

      private

      # Extract the error message from a Cline log.
      #
      # @param error_log [Cline::Log] The error log object
      # @return [String] The error message
      def extract_error_message(error_log)
        error_log.err&.message ||
          error_log.error_message ||
          error_log.error_name ||
          error_log.msg ||
          error_log.to_s.strip
      end

      # Format a question asked by the Cline CLI as a plain text question to be asked to a user.
      # Questions from the Cline ask_question tool are structured inputs carrying the question text and optional
      # options: the question text is used, followed by the numbered options when there are some.
      #
      # @param question [::Cline::SessionMessage::MessageContent::ToolUseInput, String, nil] The question input given by Cline
      # @return [String] The question as text, with its numbered options if any
      def format_question(question)
        return question.to_s unless question.respond_to?(:question)

        options = question.respond_to?(:options) ? Array(question.options) : []
        return question.question.to_s if options.empty?

        <<~EO_QUESTION.chomp
          #{question.question}
          #{options.each_with_index.map { |option, idx_option| "#{idx_option + 1}. #{option}" }.join("\n")}
        EO_QUESTION
      end

      # Process a user prompt.
      #
      # @param user_prompt [String] The rendered user prompt
      # @return [String] The output of the prompt
      def prompt(user_prompt)
        # Call the Cline CLI
        result = cline_cli.task(
          user_prompt,
          system: @system_prompt,
          # Questions asked by Cline are structured inputs (question text and possible options):
          # format them as plain text questions before asking the user.
          on_question: respond_to?(:ask, true) ? proc { |question| ask(format_question(question)) } : nil,
          on_message: proc do |message, _last, _previous_version|
            # Look for any output artifact from the answers
            if message.role == 'assistant'
              message.content&.each do |content|
                parse_output_artifacts(content.text || '')
              end
            end
            # Track usage (cost and tokens) of API requests, and publish it realtime in the run info.
            # Messages are keyed by their timestamp, as the same message can be updated (last version wins),
            #   and the usage of all API requests of the session is summed to give the run's cumulative usage.
            next unless (usage = message.usage)

            @usage_by_ts[message.ts] = usage
            usages = @usage_by_ts.values
            publish_run_info(
              usage: {
                cost: usages.sum { |run_usage| run_usage.cost || 0.0 },
                input_tokens: usages.sum { |run_usage| run_usage.input_tokens || 0 },
                output_tokens: usages.sum { |run_usage| run_usage.output_tokens || 0 },
                cache_read_tokens: usages.sum { |run_usage| run_usage.cache_read_tokens || 0 },
                cache_write_tokens: usages.sum { |run_usage| run_usage.cache_write_tokens || 0 },
                # Context tokens are not summed, as each API request contains the full context: keep the last request's value.
                context_tokens: usages.last&.context_tokens,
                context_tokens_limit: usages.last&.context_tokens_limit
              }
            )
          end,
          **@cli_options
        )
        raise ClineError, "Error: #{extract_error_message(result[:error])}".strip if result[:error]

        # Keep the context in case we need to resume it
        if cline_cli.session&.messages
          @context.concat(
            deep_json_safe(
              cline_cli.session.messages.map.with_index do |message, idx_message|
                curated_content = message.content.map.with_index do |content, idx_content|
                  curated_message = {
                    type: content.type,
                    text: (
                      if idx_message.zero? && idx_content.zero?
                        # First message is the user prompt, but we don't want to include the previous sessions context from it
                        session_context_user_prompt(user_prompt)
                      else
                        content.thinking || content.text
                      end
                    ),
                    input:
                      if content.input&.question
                        {
                          question: content.input.question,
                          options: content.input.options
                        }.compact
                      end,
                    content: content.content
                  }.compact
                  curated_message.keys == [:type] ? nil : curated_message
                end.compact
                curated_content.empty? ? nil : { role: message.role, content: curated_content }
              end.compact
            )
          )
        end

        result[:message]&.content&.last&.text || ''
      end

      # Get the text of the user prompt to keep in the session context.
      # The previous sessions context artifact is left out of it: it is itself derived from the session context,
      #   so keeping it would nest the context into itself on each run.
      #
      # @param user_prompt [String] The rendered user prompt given to the prompt rendering strategy
      # @return [String] The text of the user prompt to keep in the session context
      def session_context_user_prompt(user_prompt)
        return user_prompt unless input_artifacts&.key?(:previous_sessions_context)

        render_user_prompt(last_rendered_instructions, input_artifacts: input_artifacts.except(:previous_sessions_context))
      end

      # Get the Cline CLI instance to use for this agent.
      # Memoize it.
      #
      # @return [::Cline::Cli] The Cline CLI instance to be used
      def cline_cli
        @cline_cli ||= begin
          # Resolve all the skills and their dependencies (taken from their YAML front matter).
          selected_skills = []
          @skills.each do |skill|
            find_skill(skill, selected_skills)
          end
          # Setup the temporary Cline global config dir
          agent_tmp_dir = "#{composable_agents_dir}/tmp/#{Time.now.utc.strftime('%F-%H-%M-%S')}#{"-#{name.gsub(/[^\w.]/, '_')}" if name}"
          ::Cline.configure do |config|
            config.debug = logger_debug?
            config.temp_dir_root = "#{agent_tmp_dir}/cline-rb"
          end
          cline_config = ::Cline::Config.open("#{agent_tmp_dir}/cline_config", create: true)
          # Copy all selected global skills in this config's skills
          if ::Cline::Config.global&.skills
            (::Cline::Config.global.skills.keys & selected_skills).each do |skill_name|
              new_skill = cline_config.skills.new(skill_name)
              new_skill.files.replace(::Cline::Config.global.skills[skill_name].files)
              new_skill.enable
              logger.debug "[Cline] - Enable global skill #{skill_name}"
              new_skill.save
            end
          end
          # Enable/disable project skills to make sure only selected ones are enabled
          ::Cline::Config.project&.skills&.each do |skill_name, skill|
            selected_skill = selected_skills.include?(skill_name)
            next if skill.enabled? == selected_skill

            if selected_skill
              logger.debug "[Cline] - Enable project skill #{skill_name}"
              skill.enable
            else
              logger.debug "[Cline] - Disable project skill #{skill_name}"
              skill.disable
            end
            skill.save
          end
          # TODO: When using skillkit, also create a global rule only containing selected skills (use skillkit if possible to generate it).
          #   Or maybe just don't use skillkit to generate this AGENTS.md file. Skills should be discoverable without it. To be tested.
          # Set the configuration
          providers = cline_config.providers(create: true)
          providers.version = 1
          providers.last_used_provider = @provider
          providers.providers = {
            @provider => {
              token_source: 'manual',
              updated_at: Time.now.utc.strftime('%FT%T.%LZ'),
              settings: {
                provider: @provider,
                api_key: @api_key,
                model: @model
              }
            }
          }
          @configure_provider&.call(providers.providers[@provider].settings)
          providers.save
          global_settings = cline_config.global_settings(create: true)
          # Don't update the Cline CLI
          global_settings.auto_update_enabled = false
          @configure_global&.call(global_settings)
          global_settings.save
          # Trust the workspace directories in this run's dedicated Cline config: the config is throwaway
          # (1 per run), so this never alters the user's global Cline trusted workspaces. This is required for
          # non-interactive runs: otherwise the Cline CLI interactively asks whether the workspace should be
          # trusted, which blocks automation.
          configure_trusted_workspaces(cline_config)
          cline_config.cli(stdout_echo: logger_debug?, verbose: logger_debug?)
        end
      end

      # Check if the agent's logger is set to a debug level.
      #
      # @return [Boolean] True if the logger level is DEBUG or lower
      def logger_debug?
        @provided_logger.respond_to?(:level) && @provided_logger.level <= ::Logger::DEBUG
      end

      # Find a skill among the current Cline environment (global and project) and recursively finds all its dependencies.
      #
      # @param skill [String] The skill name we are looking for
      # @param found_skills [Array<String>] In place list of skills that are already found (so we don't need to look for them again)
      #   If found, the skill and its dependencies will be added to this array.
      def find_skill(skill, found_skills)
        return if found_skills.include?(skill)

        # Find the skill among the global or local configs
        found_skill = (::Cline::Config.global&.skills && ::Cline::Config.global.skills[skill]) ||
          (::Cline::Config.project&.skills && ::Cline::Config.project.skills[skill])
        raise MissingSkillError, "Cline Skill #{skill} is unknown, neither in the global nor project configurations" unless found_skill

        found_skills << skill
        # Now look for its dependencies
        (found_skill.yaml_front_matter.dig(*%i[metadata dependencies]) || []).each do |skill_dep|
          find_skill(skill_dep, found_skills)
        end
      end

      # Trust the configured workspace directories in a Cline config.
      # This only affects the given (ephemeral) config, never the user's global Cline trusted workspaces.
      #
      # @param cline_config [::Cline::Config] The Cline config to configure
      # @return [void]
      def configure_trusted_workspaces(cline_config)
        workspace_dirs = @trusted_workspaces.flat_map { |workspace_dir| trusted_workspace_paths(workspace_dir) }.uniq
        return if workspace_dirs.empty?

        cline_trusted_workspaces = cline_config.trusted_workspaces(create: true)
        cline_trusted_workspaces.trusted_workspaces = Array(cline_trusted_workspaces.trusted_workspaces) | workspace_dirs
        cline_trusted_workspaces.save
        logger.debug "[Cline] - Trust workspaces #{workspace_dirs.join(', ')}"
      end

      # Get the paths identifying a workspace directory in the Cline config.
      # Both the expanded path and, when it exists, its real path are given, so that symlinked or junction
      # paths match the path seen by the Cline CLI on any platform.
      #
      # @param workspace_dir [String] The workspace directory
      # @return [Array<String>] The canonical absolute paths identifying the workspace directory
      def trusted_workspace_paths(workspace_dir)
        expanded_path = ::File.expand_path(workspace_dir)
        ::File.exist?(expanded_path) ? [expanded_path, ::File.realpath(expanded_path)].uniq : [expanded_path]
      end
    end
  end
end
