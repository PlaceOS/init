require "micrate"
require "pg"
require "pg-orm"
require "./migration"
require "./migration_check"
require "./constants"

module Migrations
  #  def self.apply_migrations
  def self.apply_all
    Micrate::DB.connection_url = PlaceOS::PG_DATABASE_URL
    PlaceOS.migrate_database!

    PgORM::PgAdvisoryLock.new("placeos-migrations").synchronize do
      {% for migration in Migration.includers.sort_by &.constant(:Ref) %}
        # FIXME: run version diffing for direction. Up only for now.
        {{ migration }}.up
      {% end %}
    end
  end
end
