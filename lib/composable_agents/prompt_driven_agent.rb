require 'time'

module ComposableAgents
  # Agent implementation that uses a prompt rendering strategy to render prompts for a prompting engine.
  # The following prompts are considered:
  # - A system prompt, that defines the Agent's behaviour, or persona.
  # - User prompts, that are used as user inputs guiding the agent.
  # - Retry prompts, used to tell the Agent that the task at hand is still incomplete and needs more work.
  #     For example when an artifact has not been created, and the agent needs to try it again.
  #
  # Prompt rendering strategies are useful because different prompt-driven agents would benefit from different
  #   prompt formats or structures (JSON, Markdown, explicit ordered lists, in-lining artifacts' contents without tools...).
  # A strategy is a module that is included in the agent's singleton class when the agent is constructed
  #   (see PromptRenderingStrategy).
  # This agent automatically records non-rendered conversation (prompts + outputs) in a `conversation` store, part of its state.
  class PromptDrivenAgent < Agent
    # @!group Public API

    # @return [String, nil] Agent's role, or nil for the agent's default
    attr_accessor :role

    # @return [String, nil] Agent's objective, or nil for the agent's default
    attr_accessor :objective

    # @return [Object, nil] Agent's original instructions, or nil if no system instructions are needed (see Instructions#initialize)
    attr_accessor :system_instructions

    # @return [String, nil] Constraints to be respected, or nil for the agent's default
    attr_accessor :constraints

    # @return [Array<Hash{Symbol => Object}>] The conversation (user prompts, responses) that happened with this agent.
    #   Each item of a conversation has the following properties:
    #   - author [String] Author of the message
    #   - at [String] UTC timestamp of the message at format YYYY-mm-dd HH:MM:SS
    #   - message [String] The message itself
    #   - question [Boolean] Is this message a question expecting a reply? Defaults to false.
    attr_reader :conversation

    # Initialize a new PromptDrivenAgent with the information needed for prompts and the selected prompt rendering strategy.
    # If no name is provided, it will default to 'Executor'.
    #
    # @param [Array<Object>] args
    # @param role [String, nil] Agent's role, or nil for the agent's default
    # @param objective [String, nil] Agent's objective, or nil for the agent's default
    # @param system_instructions [Object, nil] Original instructions for the agent, or nil if no system instructions are needed.
    #   The kind of instructions that can be given are defined by the Instructions's constructor (see Instructions#initialize).
    # @param constraints [String, nil] Constraints to be respected, or nil for the agent's default
    # @param strategy [Module] The prompt rendering strategy.
    #   Strategies must not define their own constructor: a strategy that can be customized exposes public accessors
    #   to be set on the agent (see PromptRenderingStrategy::MarkdownHeavyFiles#artifacts_directory=).
    # @param [Hash{Symbol => Object}] kwargs
    def initialize(
      *args,
      role: nil,
      objective: nil,
      system_instructions: nil,
      constraints: nil,
      strategy: PromptRenderingStrategy::Markdown,
      **kwargs
    )
      singleton_class.include strategy
      super(*args, **kwargs)
      @role = role
      @objective = objective
      @system_instructions = system_instructions
      @constraints = constraints
      @conversation = []
      @output_artifacts = {}
      @output_artifacts_errors = {}
    end

    # Execute the agent to generate some output artifacts based on some input artifacts.
    #
    # @param user_instructions [Object, nil] Instructions for the user prompt, that will be rendered.
    #   The kind of instructions that can be given are defined by the Instructions's constructor (see Instructions#initialize).
    # @param input_artifacts [Hash{Symbol => Object}] The input artifacts content, per artifact name
    # @return [Hash{Symbol => Object}] The output artifacts
    def run(user_instructions: nil, **input_artifacts)
      super
      @input_artifacts = input_artifacts
      @system_prompt = render_system_prompt(render_instructions(@system_instructions))
      logger.debug "System prompt: #{@system_prompt}"
      converse(user_instructions, input_artifacts: @input_artifacts, author: 'User')
      # Raise an exception if some output artifacts have errors.
      output_artifacts_errors = output_artifacts_errors_to_raise
      raise OutputArtifactsError, output_artifacts_errors unless output_artifacts_errors.empty?

      @output_artifacts
    end

    # @!group Internal

    # Define input artifacts contracts
    #
    # @return [Hash{Symbol => Object}] Set of input artifacts description, per artifact name
    def input_artifacts_contracts
      {
        user_instructions: {
          description: 'User instructions',
          optional: true
        }
      }
    end

    # Define output artifacts contracts
    #
    # @return [Hash{Symbol => Object}>] Set of output artifacts description, per artifact name
    def output_artifacts_contracts
      {}
    end

    # Export the agent state for persistence
    #
    # @return [Object] Serialized state that can be marshalled to JSON
    def export_state
      deep_transform_keys(
        {
          conversation: @conversation.map do |message|
            message.merge(at: message[:at].strftime('%F %T'))
          end
        },
        &:to_s
      )
    end

    # Import the agent state from persistence
    #
    # @param state [Object] Serialized state
    def import_state(state)
      @conversation = deep_transform_keys(state, &:to_sym)[:conversation].map do |message|
        message.merge(at: Time.parse("#{message.delete(:at)} UTC"))
      end
    end

    # Save an output artifact.
    # This method can be used at anytime while prompting, when the agent is able to produce an output artifact.
    #
    # @param artifact_name [Symbol] Output artifact name
    # @param content [Object] Output artifact content
    def save_output_artifact(artifact_name, content)
      @output_artifacts[artifact_name] = content
      @output_artifacts_errors.delete(artifact_name)
      logger.debug "[Artifact] - Received output artifact #{artifact_name}"
    end

    # Report an error on an output artifact.
    # This method can be used at anytime while prompting, when the agent is unable to produce an output artifact
    #   because of an error that should be communicated back to the agent.
    # Make sure previous versions of this output artifact are removed to not store wrong versions by mistake.
    #
    # @param artifact_name [Symbol] Output artifact name
    # @param error [String] Error associated to this output artifact
    def report_error_for_output_artifact(artifact_name, error)
      @output_artifacts.delete(artifact_name)
      @output_artifacts_errors[artifact_name] = error
      # TODO: Make this as a warning message
      logger.debug "[Artifact] - Should have received content for output artifact `#{artifact_name}` " \
        "but the following error occurred: #{error}"
    end

    # Return the currently saved output artifacts
    #
    # @return [Hash{Symbol => Object}] The currently saved output artifacts
    def saved_output_artifacts
      @output_artifacts
    end

    private

    # @return [Hash{Symbol => Object}, nil] The input artifacts of the current run, or nil if no run has started yet.
    #   Available to this agent's prompt rendering strategies.
    attr_reader :input_artifacts

    # @return [String, nil] The rendered instructions of the last user prompt given to this agent, or nil if none.
    #   Available to this agent's backend implementations (see Cline::Agent#prompt) to curate their session context.
    attr_reader :last_rendered_instructions

    # Get the output artifacts errors that should raise an {OutputArtifactsError} at the end of a run.
    # By default, all the errors that were reported during the run should raise.
    # This is a hook that other mixins can override to restrict the errors that should raise.
    #
    # @return [Hash{Symbol => String}] The output artifacts errors that should raise, per artifact name
    def output_artifacts_errors_to_raise
      @output_artifacts_errors
    end

    # Render instructions using the prompt rendering strategy.
    # Returns nil if instructions is nil.
    #
    # @param instructions [Object, nil] Instructions to render, or nil if none (see Instructions#initialize).
    # @return [String, nil] The rendered instructions, or nil if none
    def render_instructions(instructions)
      return nil unless instructions

      render_instructions_list(
        Instructions.new(instructions).map do |instruction_type, instruction|
          send(:"render_instruction_#{instruction_type}", instruction)
        end
      )
    end

    # Prompt a user prompt and record it with its response in the conversation.
    #
    # @param instructions [Object, nil] The instructions for the user prompt (see Instructions#initialize), or nil if none
    # @param input_artifacts [Hash{Symbol => Object}] The input artifacts content, per artifact name
    # @param author [String] Author of this message. Usually User if it is user input, but can be Orchestrator or anything else
    def converse(instructions, input_artifacts: {}, author: 'Orchestrator')
      rendered_instructions = render_instructions(instructions)
      @last_rendered_instructions = rendered_instructions
      rendered_user_prompt = render_user_prompt(rendered_instructions, input_artifacts:)
      logger.debug "Rendered User prompt: #{rendered_user_prompt}"
      track_message(message: rendered_instructions, author:)
      response = prompt(rendered_user_prompt)
      logger.debug "Raw Agent #{full_name} response: #{response}"
      track_message(message: response, author: "Agent #{full_name}")
    end

    # Process a user prompt.
    #
    # @param user_prompt [String] The rendered user prompt
    # @return [String] The output of the prompt
    def prompt(user_prompt)
      raise NotImplementedError, 'This method should be implemented by a PromptDrivenAgent subclass'
    end

    # Track a message that is part of the conversation with this agent
    #
    # @param message [String, #to_hash, nil] The message content, as a String or an object that can be hashed, or nil if none.
    #   Nil attributes of the hashed message are not kept in the conversation.
    # @param author [String] Author of the message.
    # @param question [Boolean] Is this message a question expecting a reply?
    def track_message(message:, author: 'Orchestrator', question: false)
      @conversation << {
        at: Time.now.utc,
        author:,
        message: message.is_a?(String) ? message : message&.to_hash&.compact,
        question:
      }
    end

    # Apply a deep nested transformation on a Hash's keys.
    # Traverse nested arrays and hashes.
    #
    # @param obj [Object] The source object to transform (could be Hash, Array, or any other object).
    # @yield [#call(key) -> Object] Transformation operation
    # @yieldparam key [Object] Source key to be transformed
    # @yieldreturn [Object] Transformed key
    # @return [Object] The transformed object
    def deep_transform_keys(obj, &)
      case obj
      when Hash
        obj.each_with_object({}) { |(key, value), result| result[yield(key)] = deep_transform_keys(value, &) }
      when Array
        obj.map { |value| deep_transform_keys(value, &) }
      else
        obj
      end
    end

    # Recursively convert any value into a plain, JSON-serializable Ruby object.
    # Some agent states contain Shale objects (e.g. Cline session messages from the cline-rb Rubygem).
    # Shale's to_json accepts no positional argument, while the JSON gem calls to_json with the generator state,
    # so JSON.dump raises ArgumentError on them. Their to_hash (and the to_hash of their collections and maps)
    # returns the equivalent plain structure, so we recurse into it to normalize nested schemas, collections and maps.
    #
    # @param value [Object] Value to normalize
    # @return [Object] Equivalent JSON-serializable value
    def deep_json_safe(value)
      case value
      when Array
        value.map { |element| deep_json_safe(element) }
      when Hash
        value.to_h { |key, element| [key, deep_json_safe(element)] }
      else
        value.respond_to?(:to_hash) ? deep_json_safe(value.to_hash) : value
      end
    end
  end
end
