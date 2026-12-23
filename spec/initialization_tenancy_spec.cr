require "./spec_helper"
require "../src/tasks/initialization"

module PlaceOS
  module Tasks
    def self.production? : Bool
      true
    end

    def self.start_platform_install(domain : String)
      Initialization.start(
        application_name: "backoffice",
        domain: domain,
        tls: false,
        email: "administrator@example.com",
        username: "Administrator",
        password: "a-test-password-12345",
        auth_host: "auth",
        metrics_route: "monitor",
        backoffice_branch: "master",
        backoffice_commit: "HEAD",
      )
    end

    describe "platform tenancy bootstrap" do
      it "gives the configured legacy domain cluster reach in its existing organisation" do
        authority = Model::Generator.authority("customer.example.com").save!
        organisation = Model::Organisation.new(
          name: "Existing customer",
          description: "Auto-created from authority #{authority.id} during PPT-526 organisation backfill",
        ).save!
        authority.organisation_id = organisation.id
        authority.save!
        operator = Model::Generator.partner(management: true).save!

        existing_admin = Entities.create_user(authority, email: "administrator@example.com", password: "existing-test-password", sys_admin: true)
        other = Model::Generator.authority("other-customer.example.com").save!
        other_organisation = Model::Generator.organisation.save!
        other.organisation_id = other_organisation.id
        other.save!

        2.times { start_platform_install(authority.domain) }

        persisted = Model::Authority.find!(authority.id.as(String))
        persisted.organisation_id.should eq organisation.id
        persisted.organisation.not_nil!.partner_staff.should be_true
        persisted.organisation.not_nil!.partner_id.should eq operator.id
        persisted.organisation.not_nil!.partner.not_nil!.management.should be_true
        persisted_admin = Model::User.find_by_email(authority.id.as(String), "administrator@example.com").not_nil!
        persisted_admin.id.should eq existing_admin.id
        persisted_admin.password_digest.should eq existing_admin.password_digest
        Model::Partner.where(management: true).count.should eq 1
        Model::Organisation.where(partner_staff: true).count.should eq 1
        other_owner = Model::Authority.find!(other.id.as(String)).organisation.not_nil!
        other_owner.id.should eq other_organisation.id
        other_owner.partner_id.should eq other_organisation.partner_id
        other_owner.partner_staff.should be_false
      end

      it "preserves management privileges for a fresh platform bootstrap" do
        start_platform_install("fresh-customer.example.com")

        authority = Model::Authority.find_by_domain("fresh-customer.example.com").not_nil!
        organisation = authority.organisation.not_nil!
        organisation.partner_staff.should be_true
        organisation.partner.not_nil!.management.should be_true
        Model::User.find_by_email(authority.id.as(String), "administrator@example.com").not_nil!.sys_admin.should be_true
      end

      it "skips the consent screen for the backoffice application" do
        start_platform_install("fresh-customer.example.com")

        application = Model::DoorkeeperApplication.where(name: "backoffice").first
        application.skip_authorization.should be_true
      end

      it "requires consent for other applications by default" do
        authority = Model::Generator.authority.save!

        application = Entities.create_application(authority: authority, name: "other", base: "https://example.com")
        application.skip_authorization.should be_false
      end

      it "attaches an existing unowned configured domain to management staff" do
        authority = Model::Generator.authority("legacy-unowned.example.com").save!

        start_platform_install(authority.domain)

        owner = Model::Authority.find!(authority.id.as(String)).organisation.not_nil!
        owner.partner_staff.should be_true
        owner.partner.not_nil!.management.should be_true
      end
    end
  end
end
