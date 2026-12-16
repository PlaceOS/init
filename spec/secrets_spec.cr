require "./spec_helper"
require "../src/tasks/secrets"

module PlaceOS::Tasks
  # An encrypted column on one record, and the inputs its model encrypts it with
  record EncryptedValue, table : String, column : String, id : String,
    encryption_id : String, level : Encryption::Level do
    # Query args are passed as arrays: splatted (tuple) args crash the Crystal 1.21.0 compiler
    def raw : String
      PgORM::Database.connection do |db|
        db.query_one("SELECT #{column} FROM #{table} WHERE id::text = $1", args: [id], as: String)
      end
    end

    def raw=(value : String)
      PgORM::Database.connection do |db|
        db.exec("UPDATE #{table} SET #{column} = $1 WHERE id::text = $2", args: [value, id])
      end
    end

    # Decrypt with an explicit secret, or the process's PLACE_SERVER_SECRET when nil
    def decrypt(secret : String? = nil) : String
      if secret
        Encryption.decrypt(string: raw, id: encryption_id, level: level, secret: secret)
      else
        Encryption.decrypt(string: raw, id: encryption_id, level: level)
      end
    end

    # Rewrite the stored value as if it had been encrypted with `secret`
    def reencrypt_with(secret : String) : String
      plain = decrypt
      self.raw = Encryption.encrypt(plain, id: encryption_id, level: level, secret: secret)
      plain
    end
  end

  OLD_SECRET   = "old-secret-#{Random::Secure.hex(8)}"
  OTHER_SECRET = "unrelated-secret-#{Random::Secure.hex(8)}"
  NEVER        = Encryption::Level::NeverDisplay

  # Saving a Settings also writes a version row into `sets`, encrypted with the
  # current secret. On a real cluster those are under the old secret too.
  def self.reencrypt_settings_versions(secret : String) : Nil
    Model::Settings.all.each do |settings|
      next if settings.settings_id.nil?
      EncryptedValue.new("sets", "settings_string", settings.id.as(String),
        settings.parent_id.as(String), settings.storage_level).reencrypt_with(secret)
    end
  end

  # One saved record of every model that `rotate_secret` covers
  def self.encrypted_values : Array(EncryptedValue)
    authority = Model::Generator.authority.save!
    authority_id = authority.id.as(String)
    zone = Model::Generator.zone.save!

    settings = Model::Generator.settings(
      settings_string: "username: admin\npassword: hunter2\n",
      encryption_level: Encryption::Level::Admin,
      zone: zone,
    ).save!

    repository = Model::Generator.repository.save!
    repository.password = "repository-password"
    repository.save!

    tenant = Model::Generator.tenant
    storage = Model::Generator.storage(authority_id: authority_id).save!
    device_proxy = Model::Generator.device_proxy(authority: authority).save!
    provider = Model::Generator.signage_ai_provider(authority: authority).save!

    [
      EncryptedValue.new("sets", "settings_string", settings.id.as(String), zone.id.as(String), Encryption::Level::Admin),
      EncryptedValue.new("repo", "password", repository.id.as(String), repository.id.as(String), NEVER),
      EncryptedValue.new("tenants", "credentials", tenant.id.to_s, tenant.domain, NEVER),
      EncryptedValue.new("storages", "access_secret", storage.id.as(String), authority_id, NEVER),
      EncryptedValue.new("device_proxies", "secrets", device_proxy.id.to_s, authority_id, NEVER),
      EncryptedValue.new("signage_ai_providers", "credentials", provider.id.to_s, authority_id, NEVER),
    ]
  end

  describe Secrets do
    before_each do
      PgORM::Database.exec_sql <<-SQL
        TRUNCATE "repo", "storages", "device_proxies", "signage_ai_providers" CASCADE
        SQL
    end

    it "re-encrypts every supported model with the new secret" do
      values = encrypted_values
      plain = values.map(&.reencrypt_with(OLD_SECRET))
      reencrypt_settings_versions(OLD_SECRET)

      # Precondition: stored values are under the old secret only
      values.zip(plain) do |value, text|
        value.raw.should start_with("\e")
        value.decrypt(OLD_SECRET).should eq text
        value.decrypt.should_not eq text
      end

      Secrets.rotate_secret(OLD_SECRET).should eq 0

      values.zip(plain) do |value, text|
        value.raw.should start_with("\e")
        value.decrypt.should eq text
        value.decrypt(OLD_SECRET).should_not eq text
      end
    end

    it "rotates the rest and returns the failures when a value can't be decrypted" do
      values = encrypted_values
      plain = values.map(&.reencrypt_with(OLD_SECRET))

      zone = Model::Generator.zone.save!
      broken = Model::Generator.settings(
        settings_string: "password: other\n",
        encryption_level: Encryption::Level::Admin,
        zone: zone,
      ).save!
      reencrypt_settings_versions(OLD_SECRET)
      bad = EncryptedValue.new("sets", "settings_string", broken.id.as(String), zone.id.as(String), Encryption::Level::Admin)
      bad.reencrypt_with(OTHER_SECRET)
      untouched = bad.raw

      Secrets.rotate_secret(OLD_SECRET).should eq 1

      # The broken value is left as it was, and everything else was still rotated
      bad.raw.should eq untouched
      values.zip(plain) { |value, text| value.decrypt.should eq text }
    end

    it "skips a model whose table doesn't exist and rotates the rest" do
      values = encrypted_values.reject(&.table.==("device_proxies"))
      plain = values.map(&.reencrypt_with(OLD_SECRET))
      reencrypt_settings_versions(OLD_SECRET)

      # As on a cluster migrated to an older schema
      PgORM::Database.exec_sql %(ALTER TABLE "device_proxies" RENAME TO "device_proxies_hidden")
      begin
        Secrets.rotate_secret(OLD_SECRET).should eq 0
      ensure
        PgORM::Database.exec_sql %(ALTER TABLE "device_proxies_hidden" RENAME TO "device_proxies")
      end

      values.zip(plain) { |value, text| value.decrypt.should eq text }
    end

    it "rotates every registered credential before reading it through the model" do
      authority = Model::Generator.authority.save!
      oauth = Model::Generator.oauth_strat(authority).save!
      application = Model::Generator.doorkeeper_application(authority)
      application.secret = "initial"
      application.save!
      Model::Generator.ldap_strat(authority).save!
      Model::Generator.broker.save!
      Model::Generator.trigger_instance.save!
      Model::Generator.user(authority).save!
      db = PgORM::Database.pool

      Model::Credentials::FIELDS.each do |table, columns|
        columns.each do |column|
          context = "#{table}.#{column}"
          old = Model::Credentials.encrypt("test-#{context}", context, OLD_SECRET)
          db.exec(%(UPDATE "#{table}" SET "#{column}" = $1), args: [old]).rows_affected.should be > 0
        end
      end

      Secrets.rotate_secret(OLD_SECRET).should eq 0

      oauth.reload!.client_secret.should eq "test-oauth_strat.client_secret"
      Model::Credentials::FIELDS.each do |table, columns|
        columns.each do |column|
          context = "#{table}.#{column}"
          db.query_all(%(SELECT "#{column}" FROM "#{table}"), as: String).each do |raw|
            raw.should start_with(Model::Credentials::PREFIX)
            Model::Credentials.decrypt(raw, context).should eq "test-#{context}"
          end
        end
      end
    end

    it "rotates None settings and their existing versions with the Support key" do
      zone = Model::Generator.zone.save!
      settings = Model::Generator.settings(
        settings_string: "name: lobby\n",
        encryption_level: Encryption::Level::None,
        zone: zone,
      ).save!
      values = [settings, settings.history.first].map do |row|
        EncryptedValue.new("sets", "settings_string", row.id.as(String), zone.id.as(String), Encryption::Level::Support)
      end
      values.each { |value| value.reencrypt_with(OLD_SECRET).should eq "name: lobby\n" }

      Secrets.rotate_secret(OLD_SECRET).should eq 0

      values.each do |value|
        value.raw.should start_with("\e")
        value.decrypt.should eq "name: lobby\n"
        Model::Settings.find!(value.id).encryption_level.none?.should be_true
      end
    end
  end
end
