# Idempotent seed for local development: one researcher account that is also a
# lab operator (so it can commission devices on the Devices page) and one project
# it belongs to. This bootstraps a usable environment on a fresh clone — e.g. a
# Linux machine — so you can log in and drive the whole flow without the console.
#
# Never seeds a usable login in production: there the account is created without a
# known password and you must set one out of band.
#
# Override the defaults with VERDEFLOW_SEED_EMAIL / VERDEFLOW_SEED_PASSWORD.

email = ENV.fetch("VERDEFLOW_SEED_EMAIL", "dev@verdeflow.local")
password = ENV.fetch("VERDEFLOW_SEED_PASSWORD", "verdeflow_dev_password")

user = User.find_or_initialize_by(email_address: email)
user.lab_operator = true
user.system_admin = true
if Rails.env.production?
  user.save! if user.new_record? # no known password in production
else
  user.password = password
  user.save!
end

project = Project.find_or_create_by!(name: "Dev lab")
Membership.find_or_create_by!(user: user, project: project) { |m| m.role = "researcher" }

puts "Seeded project '#{project.name}' (#{project.public_id})"
if Rails.env.production?
  puts "Seeded user #{user.email_address} (set a password out of band)."
else
  puts "Seeded login: #{user.email_address} / #{password} (lab operator + system admin)."
end
