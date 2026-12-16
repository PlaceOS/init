require "ed25519"

module PlaceOS::Tasks::Secrets
  extend self
  Log = ::Log.for(self)

  def instance_secret_key
    # Sodium::Sign::SecretKey.new.key.hexstring
    Ed25519::SigningKey.new.key_bytes.hexstring
  end

  enum RotateResult
    Rotated     # was encrypted, re-encrypted with the new secret
    Unencrypted # nil or not encrypted, nothing to rotate
    Failed      # could not be decrypted with the old secret, left unchanged
  end

  macro update_secret(old_secret, model, field, level, id)
    begin
      %value = {{ model }}.{{ field.id }}
      if %value.nil?
        RotateResult::Unencrypted
      else
        %was_encrypted = Encryption.is_encrypted?(%value)
        %secret = Encryption.decrypt(
          string: %value,
          level: {{ level }},
          id: {{ id }},
          secret: {{ old_secret }},
        )
        {{ model }}.{{ field.id }} = %secret
        # Incomplete sanity check that the value was correctly decrypted
        if %secret.valid_encoding?
          {{ model }}.save!
          %was_encrypted ? RotateResult::Rotated : RotateResult::Unencrypted
        else
          Log.warn { "incorrectly decrypted secret for #{{{ model }}.id}" }
          RotateResult::Failed
        end
      end
    rescue error
      Log.error(exception: error) { "failed to decrypt secret on #{{{ model }}.id}" }
      RotateResult::Failed
    end
  end

  # Rotates one encrypted field across every record of a model, logs a summary
  # for it and adds its counts to `totals`. `level` and `id` are expressions
  # evaluated per record, which is available as `model`.
  #
  # Skipped if the model's table doesn't exist, as on clusters migrated to an
  # older schema than the models version this task was built with.
  macro rotate_all(totals, kind, klass, field, level, id)
    %table = {{ klass }}.table_name
    if table_exists?(%table)
      %counts = Hash(RotateResult, Int32).new(0)
      {{ klass }}.all.each do |model|
        %counts[update_secret(old_secret, model, {{ field }}, {{ level }}, {{ id }})] += 1
      end
      log_rotation({{ kind }}, %counts)
      %counts.each { |%result, %count| {{ totals }}[%result] += %count }
    else
      Log.info { "skipping #{{{ kind }}}: table #{%table} does not exist" }
    end
  end

  private def table_exists?(table : String) : Bool
    PgORM::Database.connection do |db|
      db.query_one("SELECT to_regclass($1) IS NOT NULL", args: [table], as: Bool)
    end
  end

  # Attempts every record, then returns the number that failed to rotate
  def rotate_secret(old_secret : String) : Int32
    Log.info { "rotating encrypted values to the new PLACE_SERVER_SECRET" }

    # Rotate raw credential columns before the ORM reads them with the new secret.
    rotated_credentials = Model::CredentialMigration.rotate!(PgORM::Database.pool, old_secret)
    totals = Hash(RotateResult, Int32).new(0)
    never_display = Encryption::Level::NeverDisplay

    # The level and id passed here must match what each model uses when it encrypts
    rotate_all(totals, "settings", Model::Settings, settings_string,
      model.storage_level, model.parent_id.as(String))
    rotate_all(totals, "repository passwords", Model::Repository, password,
      never_display, model.id.as(String))
    rotate_all(totals, "tenant credentials", Model::Tenant, credentials,
      never_display, model.domain)
    rotate_all(totals, "storage secrets", Model::Storage, access_secret,
      never_display, model.authority_id || model.access_key)
    rotate_all(totals, "device proxy secrets", Model::DeviceProxy, secrets,
      never_display, model.authority_id)
    rotate_all(totals, "signage AI provider credentials", Model::SignageAIProvider, credentials,
      never_display, model.authority_id || "shared")

    rotated = totals[RotateResult::Rotated] + rotated_credentials
    failed = totals[RotateResult::Failed]
    if failed.zero?
      Log.info { "rotated #{rotated} encrypted values, 0 failed" }
    else
      Log.error { "rotated #{rotated} encrypted values, #{failed} FAILED (see errors above)" }
    end

    failed
  end

  private def log_rotation(kind : String, counts : Hash(RotateResult, Int32))
    message = "rotated #{counts[RotateResult::Rotated]} encrypted #{kind} " \
              "(#{counts[RotateResult::Unencrypted]} not encrypted, #{counts[RotateResult::Failed]} failed)"
    if counts[RotateResult::Failed].zero?
      Log.info { message }
    else
      Log.warn { message }
    end
  end
end
