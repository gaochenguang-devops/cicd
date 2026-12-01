# 建/更新 LDAP 认证源（社区版原生支持：用户级 LDAP 登录 + 首次登录自动建号）
cols = LdapAuthSource.column_names
puts "columns=#{cols.join(',')}"

wanted = {
  "host" => "192.168.200.12",
  "port" => 389,
  "tls_mode" => "plain_ldap",
  "verify_peer" => false,
  "account" => "cn=admin,dc=corp,dc=local",
  "account_password" => ENV.fetch("LDAP_BIND_PASS"),
  "base_dn" => "ou=people,dc=corp,dc=local",
  "attr_login" => "uid",
  "attr_firstname" => "givenName",
  "attr_lastname" => "sn",
  "attr_mail" => "mail",
  "onthefly_register" => true
}
wanted["filter"] = "" if cols.include?("filter")
wanted["ldap_filter"] = "" if cols.include?("ldap_filter")

src = LdapAuthSource.find_by(name: "corp-ldap") || LdapAuthSource.new(name: "corp-ldap")
src.assign_attributes(wanted.select { |k, _| cols.include?(k) })
src.save!
puts "auth_source=#{src.id} name=#{src.name} #{src.host}:#{src.port} base=#{src.base_dn} onthefly=#{src.onthefly_register}"

test_login = ENV["LDAP_TEST_UID"]
test_pass  = ENV["LDAP_TEST_PASS"]
if test_login && test_pass
  ok = begin
    src.authenticate(test_login, test_pass)
  rescue => e
    "err:#{e.class}:#{e.message}"
  end
  puts "ldap_auth_test(#{test_login})=#{ok == true ? 'OK' : ok.inspect}"
end

puts "version=#{OpenProject::VERSION::STRING}"
puts "enterprise_active=#{begin; EnterpriseToken.active?; rescue => e; "err:#{e.class}"; end}"
%i[ldap_groups openid_connect gitlab_integration].each do |f|
  v = begin
    EnterpriseToken.allows_to?(f)
  rescue => e
    "err:#{e.class}"
  end
  puts "enterprise_#{f}=#{v}"
end
