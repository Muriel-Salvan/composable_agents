require 'json'
require 'tmpdir'

describe ComposableAgents::Cline::Agent do
  describe 'context with Resumable' do
    around do |example|
      Dir.mktmpdir do |dir|
        @composable_agents_dir = dir
        example.run
      end
    end

    attr_reader :composable_agents_dir

    # Create an orchestrating agent running a Cline agent in 2 sequential resumable steps.
    #
    # @param cline_agent [ComposableAgents::Cline::Agent] The Cline agent to run in each step
    # @param skip_step2 [Boolean] Should the second step be skipped (simulating an interruption after the first step)?
    # @return [ComposableAgents::Agent] The orchestrating agent
    def orchestrator_agent(cline_agent, skip_step2: false)
      agent = Class.new(ComposableAgents::Agent) do
        prepend ComposableAgents::Mixins::Resumable

        attr_accessor :cline_agent
        attr_accessor :skip_step2

        def run(**input_artifacts)
          super
          @artifacts.merge!(input_artifacts)
          step_agent(cline_agent)
          step_agent(cline_agent) unless skip_step2
          @artifacts
        end
      end.new(composable_agents_dir:, run_id: 'test-run')
      agent.cline_agent = cline_agent
      agent.skip_step2 = skip_step2
      agent
    end

    it 'gives the context of the previous steps when resuming after an interruption' do
      # Interrupted run: only the first step is executed
      interrupted_cline_agent = cline_agent(composable_agents_dir:)
      mock_cline_for(interrupted_cline_agent, [{ stdout: 'Assistant Output #1' }])
      orchestrator_agent(interrupted_cline_agent, skip_step2: true).run(user_instructions: 'First message')
      expect(interrupted_cline_agent.spy[:user_prompts].size).to eq 1

      # Resume with a brand new Cline agent: its context is restored from the steps persisted on disk
      resumed_cline_agent = cline_agent(composable_agents_dir:)
      mock_cline_for(resumed_cline_agent, [{ stdout: 'Assistant Output #2' }])
      orchestrator_agent(resumed_cline_agent).run(user_instructions: 'First message')

      # The Cline CLI stub records all the calls of this test:
      #   the first step was restored from disk, and only the second step was executed.
      user_prompts = resumed_cline_agent.spy[:user_prompts]
      expect(user_prompts.size).to eq 2
      context_from_interrupted_run = [
        session_message('user', expected_user_prompt('RENDERED_TEXT: First message')),
        session_message('assistant', 'Assistant Output #1')
      ]
      # The second step received the context of the interrupted run
      expect(user_prompts.last).to eq(
        expected_user_prompt('RENDERED_TEXT: First message', context: context_from_interrupted_run)
      )
      expect(resumed_cline_agent.spy_input_artifacts).to eq [
        { previous_sessions_context: context_from_interrupted_run }
      ]
      # The resumed agent keeps accumulating its context as if it was not interrupted
      expect(resumed_cline_agent.export_state['context']).to eq(
        JSON.parse(
          JSON.dump(
            context_from_interrupted_run + [
              session_message('user', expected_user_prompt('RENDERED_TEXT: First message')),
              session_message('assistant', 'Assistant Output #2')
            ]
          )
        )
      )
    end
  end
end
