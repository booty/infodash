# frozen_string_literal: true

module InfoDash
  module Auth
    # Policy centralizes the three-part authorization rule: capability, token
    # profile grant, and profile/source link. Routes ask one question rather than
    # reproducing security checks in different orders.
    class Policy
      def initialize(profile_links)
        @profile_links = profile_links
      end

      # Every denial uses the same public message. Revealing whether a profile or
      # source exists would let an otherwise valid token enumerate private IDs.
      def authorize!(context, capability:, profile_id: nil, source_id: nil)
        allowed = context.capabilities.include?(capability)
        allowed &&= context.profiles.include?(profile_id) if profile_id
        if profile_id && source_id
          allowed &&= @profile_links.linked?(profile_id: profile_id, source_id: source_id)
        end

        raise Forbidden, "Insufficient grant" unless allowed

        true
      end
    end
  end
end
