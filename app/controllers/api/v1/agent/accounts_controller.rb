module Api
  module V1
    module Agent
      class AccountsController < BaseController
        before_action :require_read_scope!

        def index
          validate_query_params!([])
          render json: { success: true, accounts: AgentApi::Serializer.accounts }
        end
      end
    end
  end
end
