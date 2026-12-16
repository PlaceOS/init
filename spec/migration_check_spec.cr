require "./spec_helper"
require "../src/migration_check"

module PlaceOS
  describe "database migration" do
    it "encrypts legacy settings and credentials even when all SQL migrations have already run" do
      settings = Model::Generator.settings(
        settings_string: "name: lobby\n",
        encryption_level: Encryption::Level::None,
        zone: Model::Generator.zone.save!,
      ).save!
      id = settings.id.as(String)
      ldap = Model::Generator.ldap_strat
      ldap.password = "directory-password"
      ldap.save!
      ldap_id = ldap.id.as(String)
      PgORM::Database.connection do |db|
        db.exec("UPDATE ldap_strat SET password = $1 WHERE id = $2", args: ["directory-password", ldap_id])
        db.exec("UPDATE sets SET settings_string = $1 WHERE id = $2", args: ["name: lobby\n", id])
      end
      Model::Settings.find!(id).is_encrypted?.should be_false

      Micrate::DB.connection_url = ENV["PG_DATABASE_URL"]
      Dir.cd("lib/placeos-models/migration") { PlaceOS.migrate_database! }

      PgORM::Database.connection do |db|
        raw = db.query_one("SELECT password FROM ldap_strat WHERE id = $1", args: [ldap_id], as: String)
        raw.should start_with(Model::Credentials::PREFIX)
      end
      Model::LdapAuthentication.find!(ldap_id).password.should eq "directory-password"
      upgraded = Model::Settings.find!(id)
      upgraded.is_encrypted?.should be_true
      upgraded.encryption_level.none?.should be_true
      upgraded.any["name"].should eq "lobby"
    end
  end
end
