require 'json'

module ComposableAgents
  module Mixins
    # Mixin providing input/output artifact validation functionality for Agents.
    # The contracts should be provided by methods named #input_artifacts_contracts and #output_artifacts_contracts
    # A contract can be one of the following objects:
    # - [String] The artifact's description
    # - [Hash\\{Symbol => Object}] The artifact's detailed contract. It can contain the following attributes:
    #   - description [String] The artifact's description. This is also the default value when the contract is expressed as a [String].
    #   - optional [Boolean] Is the artifact optional? Defaults to false.
    #   - type [Symbol] The type of this artifact. Defaults to :text.
    #     Possible values are:
    #     - `text` for raw text.
    #     - `markdown` for Markdown.
    #     - `json` for JSON.
    #     Type can be used by some agents to tailor their output format and prompts.
    module ArtifactContract
      # @!group Public API

      # Raised when required input artifacts are missing
      class MissingInputArtifactError < RuntimeError
      end

      # Raised when expected output artifacts are missing
      class MissingOutputArtifactError < RuntimeError
      end

      # Raised when validations on artifact types are failing
      class ArtifactTypeError < RuntimeError
      end

      # Constructor
      #
      # @param [Array<Object>] args
      # @param input_artifacts_contracts [Hash{Symbol => Object}, nil] Hash of input artifact names and their contracts,
      #   or nil if provided through the input_artifacts_contracts method
      # @param output_artifacts_contracts [Hash{Symbol => Object}, nil] Hash of output artifact names and their contracts,
      #   or nil if provided through the output_artifacts_contracts method
      # @param [Hash{Symbol => Object}] kwargs
      def initialize(
        *args,
        input_artifacts_contracts: nil,
        output_artifacts_contracts: nil,
        **kwargs
      )
        super(*args, **kwargs)
        @input_artifacts_contracts = input_artifacts_contracts
        @output_artifacts_contracts = output_artifacts_contracts
      end

      # @!group Internal

      # Execute the agent to generate some output artifacts based on some input artifacts.
      #
      # @param input_artifacts [Hash{Symbol => Object}] The input artifacts content
      # @return [Hash{Symbol => Object}] Output artifacts content
      # @raise [MissingInputArtifactError] If required input artifacts are missing
      # @raise [MissingOutputArtifactError] If expected output artifacts are missing after run
      def run(**input_artifacts)
        validate_input_artifacts(input_artifacts)
        output_artifacts = super(**input_artifacts.slice(*normalized_input_artifacts_contracts.keys))
        validate_output_artifacts(output_artifacts)
        output_artifacts
      end

      private

      # Restrict the output artifacts errors that should raise an {OutputArtifactsError} at the end of a run
      #   to only those concerning artifacts defined in the output artifacts contracts.
      # Errors on artifacts that are not part of the contracts are ignored.
      #
      # @return [Hash{Symbol => String}] The output artifacts errors that should raise, per artifact name
      def output_artifacts_errors_to_raise
        (defined?(super) ? super : {}).slice(*normalized_output_artifacts_contracts.keys)
      end

      # Define input artifacts contracts
      #
      # @return [Hash{Symbol => Object}] Set of input artifacts contract, per artifact name
      def input_artifacts_contracts
        # If the contracts were given by the constructor, use them
        (defined?(super) ? super : {}).merge(@input_artifacts_contracts || {})
      end

      # Define output artifacts contracts
      #
      # @return [Hash{Symbol => Object}] Set of output artifacts contract, per artifact name
      def output_artifacts_contracts
        # If the contracts were given by the constructor, use them
        (defined?(super) ? super : {}).merge(@output_artifacts_contracts || {})
      end

      # Normalize artifacts' contracts
      #
      # @param artifacts_contracts [Hash{Symbol => Object}] The artifacts contracts to be normalized
      # @return [Hash{Symbol => Hash{Symbol => Object}}] The normalized artifacts contracts (always in their Hash form as described in the class documentation)
      def normalize_contracts(artifacts_contracts)
        artifacts_contracts.to_h do |art_name, contract_def|
          contract_def = { description: contract_def } unless contract_def.is_a?(Hash)
          [
            art_name,
            # Default values
            {
              description: 'Artifact',
              optional: false
            }.merge(contract_def)
          ]
        end
      end

      # Retrieve and memoize normalized input artifacts contracts
      #
      # @return [Hash{Symbol => Hash{Symbol => Object}}] Set of normalized input artifacts contract, per artifact name
      def normalized_input_artifacts_contracts
        @normalized_input_artifacts_contracts ||= normalize_contracts(input_artifacts_contracts)
      end

      # Retrieve and memoize normalized output artifacts contracts
      #
      # @return [Hash{Symbol => Hash{Symbol => Object}}] Set of normalized output artifacts contract, per artifact name
      def normalized_output_artifacts_contracts
        @normalized_output_artifacts_contracts ||= normalize_contracts(output_artifacts_contracts)
      end

      # Validate that all required input artifacts are present
      #
      # @param artifacts [Hash{Symbol => Object}] Input artifacts to validate
      # @raise [MissingInputArtifactError] If any required artifacts are missing
      def validate_input_artifacts(artifacts)
        artifacts_contracts = normalized_input_artifacts_contracts.reject { |_name, contract| contract[:optional] }
        missing_inputs = artifacts_contracts.keys - artifacts.keys
        unless missing_inputs.empty?
          raise MissingInputArtifactError, "Missing required input artifacts:\n#{
            missing_inputs.map do |artifact_name|
              "* #{artifact_name}: #{artifacts_contracts[artifact_name][:description]}"
            end.join("\n")
          }"
        end
        validate_artifacts_types(artifacts, normalized_input_artifacts_contracts)
      end

      # Validate that all expected output artifacts are present
      #
      # @param artifacts [Hash{Symbol => Object}] Output artifacts to validate
      # @raise [MissingOutputArtifactError] If any expected artifacts are missing
      def validate_output_artifacts(artifacts)
        artifacts_contracts = normalized_output_artifacts_contracts.reject { |_name, contract| contract[:optional] }
        missing_outputs = artifacts_contracts.keys - artifacts.keys
        unless missing_outputs.empty?
          raise MissingOutputArtifactError, "Agent failed to produce expected output artifacts:\n#{
            missing_outputs.map do |key|
              "* #{key}: #{artifacts_contracts[key][:description]}"
            end.join("\n")
          }"
        end
        validate_artifacts_types(artifacts, normalized_output_artifacts_contracts)
      end

      # Validate the types of the artifacts.
      #
      # @param artifacts [Hash{Symbol => Object}] The artifacts to validate
      # @param artifacts_contracts [Hash{Symbol => Hash{Symbol => Object}}] The artifacts contracts
      def validate_artifacts_types(artifacts, artifacts_contracts)
        # Validate the types if provided
        artifacts.each do |artifact_name, content|
          required_type = artifacts_contracts.dig(artifact_name, :type)
          next unless required_type

          case required_type
          when :text, :markdown
            unless content.is_a?(String)
              raise ArtifactTypeError, "Artifact #{artifact_name} should be a #{required_type} String but is actually a #{content.class.name}"
            end
          when :json
            begin
              unless JSON.parse(JSON.dump(content)) == content
                raise ArtifactTypeError, "Artifact #{artifact_name} should be a JSON object but serializing it into JSON changed its data"
              end
            rescue StandardError => e
              raise if e.is_a?(ArtifactTypeError)

              raise ArtifactTypeError, "Artifact #{artifact_name} should be a JSON object but parsing it raised error: #{e}"
            end
          else
            raise ArtifactTypeError, "Unknown artifact type: #{required_type}"
          end
        end
      end
    end
  end
end
