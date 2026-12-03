require 'json'

shared_examples 'a prompt driven agent' do |opts|
  # Possible options for opts:
  # - new_agent [#call(example, **kwargs) -> Agent] Factory proc that initializes a new agent, decorated for testing purposes.
  #   The returned instance should provide the method `spy -> Hash{Symbol, Object}` so that the test scenarios can inspect the agent.
  #   The returned spy should have the following properties:
  #     - system_prompt [Object] The last rendered system prompt
  #     - user_prompts [Array<Object>] The ordered list of user prompts
  #   - Param example [RSpec::Core::ExampleGroup] The example calling this factory
  #   - Param mocked_assistant_outputs [Array<Object>, Object] List of (or single) assistant outputs to mock.
  #     An output can be one of:
  #     - [String] The text output of the assistant.
  #     - [Hash{Symbol => Object}] A more detailed structure describing the output:
  #       - text [String] The text output of the assistant (same as the String version of the output).
  #         This raw text can include output artifact blocks, as parsed by the used prompt rendering strategy.
  #         The test suite's mock is responsible for processing them like a real run would:
  #         valid blocks save their artifacts, while malformed JSON blocks report errors on their artifacts.
  #       - output_artifacts [Hash{Symbol => Object}] The output artifacts that should be mocked by the run.
  #   - Param kwargs [Hash] The parameters to be given to the agent's constructor
  #   - Return [Agent] The new agent decorated instance
  # - default_conversation_name [String] The default conversation name
  # - named_agent_conversation_name [String] The conversation name used for an agent named 'Test Assistant'

  # Set default values
  opts.replace(
    {
      default_conversation_name: 'Agent'
    }.merge(opts)
  )

  # @return [Hash{Symbol => Object}] The shared examples options, now accessible to examples' helpers
  attr_reader :opts

  before do
    @opts = opts
  end

  # Instantiate a new agent, decorated for the tests
  #
  # @param mocked_assistant_outputs [Array<String>, String] List of (or single) assistant outputs to mock
  # @param kwargs [Hash] The parameters to be given to the agent's constructor
  # @return [Agent] The new agent decorated instance
  def new_agent(mocked_assistant_outputs: [], **kwargs)
    opts[:new_agent].call(
      self,
      mocked_assistant_outputs:,
      strategy: ComposableAgentsTest::TestRenderingStrategy,
      **kwargs
    )
  end

  describe '#initialize' do
    it 'is initialized with parameters defining a prompt-driven agent' do
      agent = new_agent(
        role: 'Test Executor',
        objective: 'Execute tests',
        system_instructions: 'Read and run test files',
        constraints: 'Don\'t write files'
      )
      expect(agent.role).to eq 'Test Executor'
      expect(agent.objective).to eq 'Execute tests'
      expect(agent.system_instructions).to eq 'Read and run test files'
      expect(agent.constraints).to eq 'Don\'t write files'
    end

    describe 'accessors' do
      it 'allows reading and writing the role' do
        agent = new_agent
        agent.role = 'New Role'
        expect(agent.role).to eq 'New Role'
      end

      it 'allows reading and writing the objective' do
        agent = new_agent
        agent.objective = 'New Objective'
        expect(agent.objective).to eq 'New Objective'
      end

      it 'allows reading and writing the system_instructions' do
        agent = new_agent
        agent.system_instructions = 'New instructions'
        expect(agent.system_instructions).to eq 'New instructions'
      end

      it 'allows reading and writing the constraints' do
        agent = new_agent
        agent.constraints = 'New constraints'
        expect(agent.constraints).to eq 'New constraints'
      end
    end
  end

  describe 'the system prompt' do
    describe 'the rendering of instructions' do
      {
        'nil system_instructions': {
          system_instructions: nil,
          system_prompt: ''
        },
        'single String': {
          system_instructions: 'Single instruction',
          system_prompt: 'RENDERED_TEXT: Single instruction'
        },
        'single Hash with :text key': {
          system_instructions: { text: 'Hash text instruction' },
          system_prompt: 'RENDERED_TEXT: Hash text instruction'
        },
        'single Hash with :ordered_list key': {
          system_instructions: { ordered_list: ['Step 1', 'Step 2', 'Step 3'] },
          system_prompt: 'RENDERED_LIST: Step 1, Step 2, Step 3'
        },
        'Hash with multiple types': {
          system_instructions: {
            text: 'Do this task:',
            ordered_list: ['First step', 'Second step']
          },
          system_prompt: 'RENDERED_TEXT: Do this task: | RENDERED_LIST: First step, Second step'
        },
        'Array of mixed types': {
          system_instructions: [
            'First instruction',
            { text: 'Second instruction' },
            { ordered_list: ['Step A', 'Step B'] }
          ],
          system_prompt: 'RENDERED_TEXT: First instruction | RENDERED_TEXT: Second instruction | RENDERED_LIST: Step A, Step B'
        }
      }.each do |description, test_data|
        context "when handling #{description}" do
          it 'sets the system prompt without artifacts' do
            agent = new_agent(system_instructions: test_data[:system_instructions])
            agent.run
            expect(agent.spy[:system_prompt]).to eq "SYSTEM_PROMPT[#{test_data[:system_prompt]}]"
          end

          it 'does not use the user instructions in the system prompt' do
            agent = new_agent(system_instructions: test_data[:system_instructions])
            agent.run(user_instructions: 'Do this')
            expect(agent.spy[:system_prompt]).to eq "SYSTEM_PROMPT[#{test_data[:system_prompt]}]"
          end

          it 'uses the input artifacts in the system prompt' do
            agent = new_agent(system_instructions: test_data[:system_instructions])
            agent.run(user_instructions: 'Do this', test_artifact: 'Content')
            expect(agent.spy[:system_prompt]).to eq "SYSTEM_PROMPT[#{test_data[:system_prompt]} with test_artifact (Content)]"
          end
        end
      end
    end
  end

  describe 'the user prompt' do
    describe 'the rendering of user instructions' do
      {
        'nil user_instructions': {
          user_instructions: nil,
          user_prompt: ''
        },
        'single String': {
          user_instructions: 'Single instruction',
          user_prompt: 'RENDERED_TEXT: Single instruction'
        },
        'single Hash with :text key': {
          user_instructions: { text: 'Hash text instruction' },
          user_prompt: 'RENDERED_TEXT: Hash text instruction'
        },
        'single Hash with :ordered_list key': {
          user_instructions: { ordered_list: ['Step 1', 'Step 2', 'Step 3'] },
          user_prompt: 'RENDERED_LIST: Step 1, Step 2, Step 3'
        },
        'Hash with multiple types': {
          user_instructions: {
            text: 'Do this task:',
            ordered_list: ['First step', 'Second step']
          },
          user_prompt: 'RENDERED_TEXT: Do this task: | RENDERED_LIST: First step, Second step'
        },
        'Array of mixed types': {
          user_instructions: [
            'First instruction',
            { text: 'Second instruction' },
            { ordered_list: ['Step A', 'Step B'] }
          ],
          user_prompt: 'RENDERED_TEXT: First instruction | RENDERED_TEXT: Second instruction | RENDERED_LIST: Step A, Step B'
        }
      }.each do |description, test_data|
        context "when handling #{description}" do
          it 'sends the instructions in the user prompt' do
            agent = new_agent(mocked_assistant_outputs: 'Assistant Output')
            agent.run(user_instructions: test_data[:user_instructions])
            expect(agent.spy[:user_prompts]).to eq ["USER_PROMPT[#{test_data[:user_prompt]}]"]
          end

          it 'does not use the user instructions in the system prompt' do
            agent = new_agent(mocked_assistant_outputs: 'Assistant Output', system_instructions: 'System instructions')
            agent.run(user_instructions: test_data[:user_instructions])
            expect(agent.spy[:system_prompt]).to eq 'SYSTEM_PROMPT[RENDERED_TEXT: System instructions]'
          end

          it 'uses the input artifacts in the user prompt' do
            agent = new_agent(mocked_assistant_outputs: 'Assistant Output')
            agent.run(user_instructions: test_data[:user_instructions], test_artifact: 'Content')
            expect(agent.spy[:user_prompts]).to eq ["USER_PROMPT[#{test_data[:user_prompt]} with test_artifact (Content)]"]
          end
        end
      end
    end
  end

  describe 'artifacts' do
    it 'completes artifacts on subsequent runs' do
      # Run the agent with an artifact for the first time
      agent = new_agent(
        mocked_assistant_outputs: [
          { output_artifacts: { out1: 'Content 1' } },
          { output_artifacts: { out2: 'Content 2' } },
          { output_artifacts: { out1: 'Content 1.1', out3: 'Content 3' } }
        ]
      )
      output_artifacts1 = agent.run(user_instructions: 'Do this task', test_artifact: 'Content').dup
      output_artifacts2 = agent.run(user_instructions: 'Do this task again', test_artifact: 'Content').dup
      output_artifacts3 = agent.run(user_instructions: 'Do this task 1 more time', test_artifact: 'Content').dup
      # Expectations on the 3 output artifacts
      expect(output_artifacts1).to eq({ out1: 'Content 1' })
      expect(output_artifacts2).to eq({ out1: 'Content 1', out2: 'Content 2' })
      expect(output_artifacts3).to eq({ out1: 'Content 1.1', out2: 'Content 2', out3: 'Content 3' })
    end

    it 'fails when output artifact JSON parsing fails' do
      agent = new_agent(
        mocked_assistant_outputs: [
          {
            text: <<~EO_OUTPUT
              Assistant Output #1
              ```json output_artifact=ARTIFACT_LOGS
              Wrong JSON
              ```
            EO_OUTPUT
          }
        ]
      )
      expect { agent.run }.to raise_error(ComposableAgents::OutputArtifactsError) do |error|
        expect(error.output_artifacts_errors).to eq(
          # Error messages differ between OS.
          logs: begin
            JSON.parse('Wrong JSON')
          rescue JSON::ParserError
            $ERROR_INFO.message
          end
        )
      end
    end

    it 'removes previous versions of output artifacts when the agent tries to generate a new one with error' do
      agent = new_agent(
        mocked_assistant_outputs: [
          # 1. Generates both :result and :logs successfully
          {
            text: <<~EO_OUTPUT
              Assistant Output #1
              ```json output_artifact=ARTIFACT_RESULT
              "ok"
              ```
              ```json output_artifact=ARTIFACT_LOGS
              "logs"
              ```
            EO_OUTPUT
          },
          # 2. Regenerates :logs successfully, but :result's JSON parsing fails
          {
            text: <<~EO_OUTPUT
              Assistant Output #2
              ```json output_artifact=ARTIFACT_LOGS
              "logs 2"
              ```
              ```json output_artifact=ARTIFACT_RESULT
              Wrong JSON
              ```
            EO_OUTPUT
          },
          # 3. Adds nothing
          {
            text: <<~EO_OUTPUT
              Assistant Output #3
              ```json output_artifact=ARTIFACT_RESULT
              "ok 3"
              ```
            EO_OUTPUT
          }
        ]
      )
      # First run produces both artifacts
      expect(agent.run).to eq(result: 'ok', logs: 'logs')
      # Second run fails parsing :result: its previous version is removed and the error is recorded
      expect { agent.run }.to raise_error(ComposableAgents::OutputArtifactsError) do |error|
        expect(error.output_artifacts_errors.keys).to eq [:result]
      end
      # Third run regenerates :result: its error is cleared, and :logs keeps its version from the failing run
      expect(agent.run).to eq(result: 'ok 3', logs: 'logs 2')
    end
  end

  describe 'conversation' do
    let(:agent) do
      new_agent(
        mocked_assistant_outputs: [
          'Assistant Output #1',
          'Assistant Output #2',
          'Assistant Output #3'
        ]
      )
    end

    it 'records the prompt' do
      agent.run(user_instructions: 'Test user prompt')
      expect_conversation(
        agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: Test user prompt' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #1' }
        ]
      )
    end

    it 'records the prompt using a specific agent name' do
      named_agent = new_agent(
        mocked_assistant_outputs: ['Assistant Output #1'],
        name: 'Test Assistant'
      )
      named_agent.run(user_instructions: 'Test user prompt')
      expect_conversation(
        named_agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: Test user prompt' },
          { author: opts[:named_agent_conversation_name], message: 'Assistant Output #1' }
        ]
      )
    end

    it 'records the prompts of several runs' do
      agent.run(user_instructions: 'Test user prompt')
      agent.run(user_instructions: 'Test another user prompt')
      agent.run(user_instructions: 'What?')
      expect_conversation(
        agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: Test user prompt' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #1' },
          { author: 'User', message: 'RENDERED_TEXT: Test another user prompt' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #2' },
          { author: 'User', message: 'RENDERED_TEXT: What?' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #3' }
        ]
      )
    end

    it 'persists the conversation through a JSON-serializable state' do
      agent.run(user_instructions: 'First message')
      agent.run(user_instructions: 'Second message')
      state = agent.export_state
      # Should be JSON-serializable
      expect { JSON.parse(JSON.dump(state)) }.not_to raise_error
      other_agent = new_agent(
        mocked_assistant_outputs: 'Other Assistant Output #1',
        name: 'Test Assistant'
      )
      other_agent.import_state(state)
      # Re-imported state should be the same
      expect(other_agent.export_state).to eq state
      expect_conversation(
        other_agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: First message' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #1' },
          { author: 'User', message: 'RENDERED_TEXT: Second message' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #2' }
        ]
      )
      # State persistence should work across runs: it continues with correct state
      other_agent.run(user_instructions: 'Third message')
      expect_conversation(
        other_agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: First message' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #1' },
          { author: 'User', message: 'RENDERED_TEXT: Second message' },
          { author: opts[:default_conversation_name], message: 'Assistant Output #2' },
          { author: 'User', message: 'RENDERED_TEXT: Third message' },
          { author: opts[:named_agent_conversation_name], message: 'Other Assistant Output #1' }
        ]
      )
    end
  end

  describe '#logger' do
    # Build an agent whose public #run logs via the given scenario.
    # The scenario receives the agent's logger (obtained via the private #logger,
    # as a self-call inside #run), so that the logger is exercised through the
    # agent's public interface only.
    #
    # @param log_scenario [Proc] Code called with the agent's logger to emit logs
    # @return [ComposableAgents::Agent] An agent whose #run is instrumented to log
    def logger_agent(&log_scenario)
      agent = new_agent
      agent.define_singleton_method(:run) { |**| log_scenario.call(logger) }
      agent
    end

    it 'writes messages with a UTC timestamp, severity and the agent full name prefix' do
      agent = logger_agent { |logger| logger.info('Hello from agent') }
      allow($stdout).to receive(:write)
      agent.run
      expect($stdout).to have_received(:write).with(
        /\A\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] \[INFO\] \[#{Regexp.escape(agent.full_name)}\] - Hello from agent\n\z/
      )
    end

    it 'delegates #log to the corresponding severity method' do
      agent = logger_agent { |logger| logger.log(Logger::WARN, 'Something warned') }
      allow($stdout).to receive(:write)
      agent.run
      expect($stdout).to have_received(:write).with(
        /\[WARN\] \[#{Regexp.escape(agent.full_name)}\] - Something warned\n\z/
      )
    end

    it 'resolves block messages lazily' do
      agent = logger_agent { |logger| logger.info { 'Lazy block message' } }
      allow($stdout).to receive(:write)
      agent.run
      expect($stdout).to have_received(:write).with(/- Lazy block message\n\z/)
    end

    it 'resolves Proc messages' do
      agent = logger_agent { |logger| logger.info(-> { 'Lazy proc message' }) }
      allow($stdout).to receive(:write)
      agent.run
      expect($stdout).to have_received(:write).with(/- Lazy proc message\n\z/)
    end

    it 'falls back to the progname when no message is given' do
      agent = logger_agent { |logger| logger.add(Logger::INFO, nil, 'progname message') }
      allow($stdout).to receive(:write)
      agent.run
      expect($stdout).to have_received(:write).with(/- progname message\n\z/)
    end
  end
end
