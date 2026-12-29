require 'fileutils'

describe ComposableAgents::Cline::Agent do
  # Build the mocked Cline run result in which the assistant asks a question to the user.
  #
  # @param question [String] The question asked by the assistant
  # @param options [Array<String>, String, nil] The options proposed for this question, if any
  # @return [Hash{Symbol => Object}] The mocked run result to be given to mock_cline_for
  def mocked_question(question, options: nil)
    {
      stub: [
        {
          session: {
            messages: [
              {
                ts: 100,
                role: 'assistant',
                content: [
                  {
                    type: 'tool_use',
                    name: 'ask_question',
                    input: { question:, options: }.compact
                  }
                ]
              }
            ]
          }
        }
      ]
    }
  end

  # Helper method to instantiate an AgentWithUserInteraction for testing
  #
  # @param preset_answers [Array<String>, String, nil] Answers to return when the agent asks questions
  # @param kwargs [Hash] Parameters to pass to the agent constructor
  # @return [AgentWithUserInteraction] The agent
  def described_agent(preset_answers: nil, **kwargs)
    Class.new(ComposableAgents::Cline::Agent) do
      prepend ComposableAgents::Mixins::UserInteraction

      # @return [Array<String>] Questions that were asked by the agent
      attr_reader :question_log

      # @param preset_answers [Array<String>, nil] List of answers to return in sequence
      # @param kwargs [Hash] Parameters to pass to the agent constructor
      def initialize(preset_answers: nil, **kwargs)
        super(**kwargs)
        @preset_answers = (preset_answers.is_a?(Array) ? preset_answers.dup : [preset_answers].compact)
        @question_log = []
      end

      private

      # Answer to a question asked by the agent
      #
      # @param question [String] The question asked by the agent
      # @return [String] The answer
      def answer_to(question)
        @question_log << question
        @preset_answers.shift || 'Default answer'
      end
    end.new(
      composable_agents_dir: '.composable_agents_test',
      strategy: ComposableAgentsTest::TestRenderingStrategy,
      preset_answers:,
      **kwargs
    )
  end

  describe 'user interaction' do
    it 'answers the assistant\'s question if needed' do
      agent = described_agent(preset_answers: 'Test answer', provider: 'test-provider', model: 'test-model')
      # Run a mock Cline session that has ask_question as the last message content.
      mock_cline_for(agent, mocked_question('What is your name?', options: %w[Alice Bob]))
      agent.run(user_instructions: 'User prompt')
      expect_conversation(
        agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: User prompt' },
          {
            author: 'Agent Unnamed (Cline test-provider/test-model)',
            message: "What is your name?\n1. Alice\n2. Bob",
            question: true
          },
          { author: 'User', message: 'Test answer' },
          { author: 'Agent Unnamed (Cline test-provider/test-model)', message: '' }
        ]
      )
      # Validate that our agent was indeed asked the question, formatted as text with its options
      expect(agent.question_log).to eq ["What is your name?\n1. Alice\n2. Bob"]
    end

    it 'asks the question as is when it has no option' do
      agent = described_agent(preset_answers: 'Test answer', provider: 'test-provider', model: 'test-model')
      mock_cline_for(agent, mocked_question('Continue?'))
      agent.run(user_instructions: 'User prompt')
      expect(agent.question_log).to eq ['Continue?']
    end

    it 'formats a single String option as a numbered option' do
      agent = described_agent(preset_answers: 'Test answer', provider: 'test-provider', model: 'test-model')
      mock_cline_for(agent, mocked_question('Continue?', options: 'Yes'))
      agent.run(user_instructions: 'User prompt')
      expect(agent.question_log).to eq ["Continue?\n1. Yes"]
    end

    it 'uses the default terminal input with the formatted question and its options' do
      agent = Class.new(ComposableAgents::Cline::Agent) do
        prepend ComposableAgents::Mixins::UserInteraction
      end.new(
        composable_agents_dir: '.composable_agents_test',
        strategy: ComposableAgentsTest::TestRenderingStrategy,
        provider: 'test-provider',
        model: 'test-model'
      )
      mock_cline_for(agent, mocked_question('What is your name?', options: %w[Alice Bob]))
      allow($stdin).to receive(:gets).and_return("Alice\n")
      allow($stdout).to receive(:puts)
      agent.run(user_instructions: 'User prompt')
      expect($stdout).to have_received(:puts).with(
        "Agent is asking a question:\nWhat is your name?\n1. Alice\n2. Bob"
      )
      expect_conversation(
        agent.conversation,
        [
          { author: 'User', message: 'RENDERED_TEXT: User prompt' },
          {
            author: 'Agent Unnamed (Cline test-provider/test-model)',
            message: "What is your name?\n1. Alice\n2. Bob",
            question: true
          },
          { author: 'User', message: 'Alice' },
          { author: 'Agent Unnamed (Cline test-provider/test-model)', message: '' }
        ]
      )
    end
  end
end
