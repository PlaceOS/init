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

  # Attempts every record, then returns the number that failed to rotate
  def rotate_secret(old_secret : String) : Int32
    Log.info { "rotating encrypted values to the new PLACE_SERVER_SECRET" }

    settings = Hash(RotateResult, Int32).new(0)
    Model::Settings.all.each do |model|
      level = model.encryption_level
      encryption_id = model.parent_id.as(String)
      settings[update_secret(old_secret, model, settings_string, level, encryption_id)] += 1
    end
    log_rotation("settings", settings)

    repositories = Hash(RotateResult, Int32).new(0)
    Model::Repository.all.each do |model|
      encryption_id = model.id.as(String)
      repositories[update_secret(old_secret, model, password, Encryption::Level::NeverDisplay, encryption_id)] += 1
    end
    log_rotation("repository passwords", repositories)

    rotated = settings[RotateResult::Rotated] + repositories[RotateResult::Rotated]
    failed = settings[RotateResult::Failed] + repositories[RotateResult::Failed]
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
