# 520-setup-demo.rb —— 校验 LDAP 登录 + 建服务账号(API token) 
src = LdapAuthSource.find_by(name: "corp-ldap")
puts "auth_source=#{src&.id}"

if ENV["LDAP_TEST_UID"] && ENV["LDAP_TEST_PASS"]
  ok = begin
    src.authenticate(ENV["LDAP_TEST_UID"], ENV["LDAP_TEST_PASS"])
  rescue => e
    "err:#{e.class}:#{e.message}"
  end
  puts "ldap_auth_test(#{ENV['LDAP_TEST_UID']})=#{ok == true ? 'OK' : ok.inspect}"
end

login = "svc-jenkins"
u = User.find_by(login: login)
if u.nil?
  u = User.new(login: login, firstname: "Service", lastname: "Jenkins",
               mail: "svc-jenkins@corp.local", admin: true,
               password: ENV.fetch("SVC_PASS"), password_confirmation: ENV.fetch("SVC_PASS"))
  u.save!
  puts "created_user=#{u.login} admin=#{u.admin}"
else
  puts "exists_user=#{u.login} admin=#{u.admin}"
end

existing = Token::API.where(user_id: u.id).first
if existing
  puts "api_token_exists=#{existing.id} (明文只在创建时可见；如需新 token 请先删旧的)"
else
  t = Token::API.create!(user: u)
  puts "api_token=#{t.plain_value}"
end

puts "users_total=#{User.where(type: 'User').count} projects_total=#{Project.count}"
