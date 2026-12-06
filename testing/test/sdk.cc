// App宿主回归只替换SQLite、认证资源与事件收集；业务、加密和SQL均执行SDK公开C接口。
// 本文件仅编入测试现场，不能进入Android/iOS产品。
#include "sdk.h"
#include <sqlite3.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cassert>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <climits>
#include <cctype>
#include <deque>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <random>
#include <set>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#include <sys/stat.h>

#ifndef APP_SDK_TEST
#error "App SDK resource fixture is test-only"
#endif
#ifdef NDEBUG
#error "Test ownership assertions must remain enabled"
#endif
#define APP_TEST_EXPORT __attribute__((visibility("default")))
using AppNotify=void(*)(uint64_t);
static std::atomic<AppNotify> app_notify{nullptr};
extern "C" APP_TEST_EXPORT void app_sdk_set_notify(AppNotify value){app_notify.store(value,std::memory_order_release);}

static std::string environment(const char *key) {
  const char *value = std::getenv(key);
  if (!value || !*value) throw std::runtime_error("Test input is missing");
  return value;
}

// SQLite只执行Core交付的语句和事务，不创建业务schema或解释记录。
class SqliteStore {
  sqlite3 *db{};
  std::recursive_mutex lock;
  bool failed{};
  sqlite3_stmt *statement(citizensdk_bytes_view_t sql,
                         const citizensdk_sql_value_t *values, uint64_t count) {
    if (failed || sql.len > INT_MAX || count > INT_MAX || (!sql.data && sql.len)) return nullptr;
    sqlite3_stmt *out{}; const char *tail{};
    if (sqlite3_prepare_v2(db,reinterpret_cast<const char *>(sql.data),static_cast<int>(sql.len),&out,&tail)!=SQLITE_OK || !out) return nullptr;
    const auto end=reinterpret_cast<const char *>(sql.data)+sql.len;
    while(tail<end && std::isspace(static_cast<unsigned char>(*tail)))++tail;
    if(tail!=end || sqlite3_bind_parameter_count(out)!=static_cast<int>(count)){sqlite3_finalize(out);return nullptr;}
    for(uint64_t i=0;i<count;++i){const auto &v=values[i];int code=SQLITE_MISUSE;
      if(v.reserved || v.bytes.len>INT_MAX){sqlite3_finalize(out);return nullptr;}
      switch(v.kind){
        case 0:code=sqlite3_bind_null(out,i+1);break;
        case 1:code=sqlite3_bind_int64(out,i+1,v.integer);break;
        case 2:code=sqlite3_bind_text(out,i+1,reinterpret_cast<const char *>(v.bytes.data),static_cast<int>(v.bytes.len),SQLITE_TRANSIENT);break;
        case 3:code=sqlite3_bind_blob(out,i+1,v.bytes.len?v.bytes.data:reinterpret_cast<const uint8_t *>(""),static_cast<int>(v.bytes.len),SQLITE_TRANSIENT);break;
      }
      if(code!=SQLITE_OK){sqlite3_finalize(out);return nullptr;}
    }
    return out;
  }
  int exec(const char *sql){return sqlite3_exec(db,sql,nullptr,nullptr,nullptr)==SQLITE_OK?0:CITIZENSDK_ERROR_STORAGE;}
public:
  SqliteStore(const std::filesystem::path &root,bool secure){
    std::filesystem::create_directories(root);chmod(root.c_str(),0700);
    auto path=root/(secure?"secure.sqlite3":"public.sqlite3");
    if(sqlite3_open_v2(path.c_str(),&db,SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE|SQLITE_OPEN_FULLMUTEX,nullptr)!=SQLITE_OK)throw std::runtime_error("Test SQLite open failed");
    chmod(path.c_str(),0600);sqlite3_busy_timeout(db,5000);
    if(exec("PRAGMA journal_mode=WAL")||exec("PRAGMA synchronous=FULL"))throw std::runtime_error("Test SQLite setup failed");
  }
  ~SqliteStore(){if(db)sqlite3_close_v2(db);}
  citizensdk_store_v1_t config(){
    citizensdk_store_v1_t value{};value.struct_size=sizeof(value);value.abi_version=CITIZENSDK_ABI_VERSION;value.context=this;
    value.run=[](void *raw,citizensdk_store_job_t job,void *ctx)->int32_t {
      auto &s=*static_cast<SqliteStore *>(raw);std::lock_guard<std::recursive_mutex> guard(s.lock);
      if(s.failed||!job)return CITIZENSDK_ERROR_STORAGE;const auto code=job(ctx);
      if(!sqlite3_get_autocommit(s.db)){s.exec("ROLLBACK");s.failed=true;return CITIZENSDK_ERROR_STORAGE;}return code;
    };
    value.execute=[](void *raw,citizensdk_bytes_view_t sql,const citizensdk_sql_value_t *args,uint64_t count,uint64_t *changes)->int32_t {
      auto &s=*static_cast<SqliteStore *>(raw);auto *p=s.statement(sql,args,count);if(!p||!changes)return CITIZENSDK_ERROR_STORAGE;
      auto code=sqlite3_step(p);while(code==SQLITE_ROW)code=sqlite3_step(p);if(code==SQLITE_DONE)*changes=sqlite3_changes64(s.db);sqlite3_finalize(p);return code==SQLITE_DONE?0:CITIZENSDK_ERROR_STORAGE;
    };
    value.query=[](void *raw,citizensdk_bytes_view_t sql,const citizensdk_sql_value_t *args,uint64_t count,uint64_t maximum,uint64_t budget,citizensdk_store_row_t row,void *ctx)->int32_t {
      auto &s=*static_cast<SqliteStore *>(raw);auto *p=s.statement(sql,args,count);if(!p||!row)return CITIZENSDK_ERROR_STORAGE;
      int32_t result=0;uint64_t rows=0;int step;
      while((step=sqlite3_step(p))==SQLITE_ROW){
        if(++rows>maximum){result=CITIZENSDK_ERROR_STORAGE;break;}
        const int n=sqlite3_column_count(p);std::vector<citizensdk_sql_value_t> cells(n);uint64_t bytes=0;
        for(int i=0;i<n;++i){auto &v=cells[i];switch(sqlite3_column_type(p,i)){
          case SQLITE_NULL:v.kind=0;break;
          case SQLITE_INTEGER:v.kind=1;v.integer=sqlite3_column_int64(p,i);break;
          case SQLITE_TEXT:v.kind=2;v.bytes.data=sqlite3_column_text(p,i);v.bytes.len=sqlite3_column_bytes(p,i);break;
          case SQLITE_BLOB:v.kind=3;v.bytes.data=static_cast<const uint8_t *>(sqlite3_column_blob(p,i));v.bytes.len=sqlite3_column_bytes(p,i);break;
          default:result=CITIZENSDK_ERROR_STORAGE;
        }bytes+=v.bytes.len;}
        if(result||bytes>budget){result=CITIZENSDK_ERROR_STORAGE;break;}
        result=row(ctx,cells.data(),cells.size());if(result)break;
      }
      if(!result&&step!=SQLITE_DONE)result=CITIZENSDK_ERROR_STORAGE;sqlite3_finalize(p);return result;
    };
    value.begin=[](void *raw){return static_cast<SqliteStore *>(raw)->exec("BEGIN IMMEDIATE");};
    value.end=[](void *raw,uint8_t commit)->int32_t {if(commit>1)return CITIZENSDK_ERROR_INVALID_ARGUMENT;return static_cast<SqliteStore *>(raw)->exec(commit?"COMMIT":"ROLLBACK");};
    value.wal=[](void *raw)->int32_t {auto &s=*static_cast<SqliteStore *>(raw);return sqlite3_wal_checkpoint_v2(s.db,nullptr,SQLITE_CHECKPOINT_FULL,nullptr,nullptr)==SQLITE_OK?0:CITIZENSDK_ERROR_STORAGE;};
    return value;
  }
};

namespace {
using FixtureKey = std::pair<uint32_t, std::array<uint8_t, 16>>;
FixtureKey fixture_key(citizensdk_host_wallet_key_ref_v1_t value) {
  FixtureKey key{value.wallet_index, {}};
  std::copy_n(value.generation.bytes, 16, key.second.begin());
  return key;
}
struct FixtureDek {
  FixtureKey key;
  std::array<uint8_t, 32> bytes{};
  ~FixtureDek() {
    volatile uint8_t *p = bytes.data();
    for (size_t i = 0; i < bytes.size(); ++i)
      p[i] = 0;
  }
};
struct FixtureStatus {
  uint64_t id;
  FixtureKey key;
  void *context;
  citizensdk_host_status_completion_v1_t complete;
};
struct FfiFixture;
struct FixtureStore {
  FfiFixture *owner{};
  citizensdk_store_v1_t sqlite{};
};
struct FfiFixture {
  std::unique_ptr<SqliteStore> secure, public_db;
  citizensdk_host_secret_vault_v1_t vault{};
  FixtureStore secure_sqlite{}, public_sqlite{};
  citizensdk_handle_t handle{};
  std::filesystem::path directory;
  std::mutex lock;
  int mode{};
  int store_failures{}, status_error{}, retire_error{};
  bool store_hold{};
  uint32_t store_pending{};
  uint64_t store_calls{}, status_calls{}, retire_calls{};
  std::condition_variable store_ready;
  uint64_t lease{};
  uint64_t next_wrap{1};
  std::mutex events_lock;
  std::deque<citizensdk_event_t> events;
  std::set<FixtureKey> keys;
  std::map<std::vector<uint8_t>, std::unique_ptr<FixtureDek>> wrapped;
  std::optional<FixtureStatus> pending;
};
std::mutex ffi_fixture_lock;
std::map<uint64_t, std::unique_ptr<FfiFixture>> ffi_fixtures;
// 只控制同步SQLite物理边界；SQL、事务和业务结果仍由真实Core与数据库执行。 / Control only the synchronous physical SQLite boundary; actual Core and the database still execute SQL, transactions, and business results.
int32_t fixture_store_run(void *raw, citizensdk_store_job_t job, void *context) {
  auto &store = *static_cast<FixtureStore *>(raw);
  auto &f = *store.owner;
  {
    std::unique_lock<std::mutex> guard(f.lock);
    ++f.store_calls;
    if (f.store_hold) {
      ++f.store_pending;
      f.store_ready.wait(guard, [&] { return !f.store_hold; });
      --f.store_pending;
    }
    if (f.store_failures != 0) {
      if (f.store_failures > 0) --f.store_failures;
      return CITIZENSDK_ERROR_STORAGE;
    }
  }
  return store.sqlite.run(store.sqlite.context, job, context);
}

citizensdk_store_v1_t fixture_config(FixtureStore &store) {
  auto config = store.sqlite;
  config.context = &store;
      config.run = fixture_store_run;
      config.execute = [](void *raw, citizensdk_bytes_view_t sql,
                          const citizensdk_sql_value_t *values, uint64_t count,
                          uint64_t *changes) {
        auto &db = static_cast<FixtureStore *>(raw)->sqlite;
        return db.execute(db.context, sql, values, count, changes);
      };
      config.query = [](void *raw, citizensdk_bytes_view_t sql,
                        const citizensdk_sql_value_t *values, uint64_t count,
                        uint64_t maximum, uint64_t budget,
                        citizensdk_store_row_t row, void *context) {
        auto &db = static_cast<FixtureStore *>(raw)->sqlite;
        return db.query(db.context, sql, values, count, maximum, budget, row, context);
      };
      config.begin = [](void *raw) {
        auto &db = static_cast<FixtureStore *>(raw)->sqlite;
        return db.begin(db.context);
      };
      config.end = [](void *raw, uint8_t commit) {
        auto &db = static_cast<FixtureStore *>(raw)->sqlite;
        return db.end(db.context, commit);
      };
      config.wal = [](void *raw) {
        auto &db = static_cast<FixtureStore *>(raw)->sqlite;
        return db.wal(db.context);
      };
  return config;
}

void fixture_event(void *raw, const citizensdk_event_t *event) {
  auto &f=*static_cast<FfiFixture *>(raw);{std::lock_guard<std::mutex> guard(f.events_lock);f.events.push_back(*event);}
  if(const auto notify=app_notify.load(std::memory_order_acquire))notify(f.handle);
}
void fixture_complete(uint64_t id, int32_t code, void *context,
                      citizensdk_host_status_completion_v1_t complete) {
  citizensdk_host_status_result_v1_t value{};
  value.struct_size = sizeof(value);
  value.abi_version = CITIZENSDK_ABI_VERSION;
  value.host_operation_id = id;
  value.error_code = code;
  complete(context, &value);
}
int32_t fixture_availability(
    void *raw, uint64_t id, void *context,
    citizensdk_host_vault_availability_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  citizensdk_host_vault_availability_result_v1_t value{};
  value.struct_size = sizeof(value);
  value.abi_version = CITIZENSDK_ABI_VERSION;
  value.host_operation_id = id;
  {
    std::lock_guard<std::mutex> g(f.lock);
    value.availability = f.mode ? CITIZENSDK_HOST_VAULT_AVAILABLE
                                : CITIZENSDK_HOST_VAULT_UNAVAILABLE;
  }
  complete(context, &value);
  return 0;
}
int32_t fixture_status(void *raw, uint64_t id,
                       citizensdk_host_wallet_key_ref_v1_t key,
                       citizensdk_host_id128_t, void *context,
                       citizensdk_host_status_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  {
    std::lock_guard<std::mutex> g(f.lock);
    ++f.status_calls;
    if (f.status_error != 0) return f.status_error;
    if (f.mode == 0 || f.mode == 2)
      return CITIZENSDK_ERROR_UNAVAILABLE;
    if (f.mode == 3) {
      if (f.pending)
        return CITIZENSDK_ERROR_BUSY;
      f.pending = FixtureStatus{id, fixture_key(key), context, complete};
      return 0;
    }
    f.keys.insert(fixture_key(key));
  }
  fixture_complete(id, 0, context, complete);
  return 0;
}
int32_t fixture_has(void *raw, uint64_t id,
                    citizensdk_host_wallet_key_ref_v1_t key, void *context,
                    citizensdk_host_bool_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  citizensdk_host_bool_result_v1_t value{};
  value.struct_size = sizeof(value);
  value.abi_version = CITIZENSDK_ABI_VERSION;
  value.host_operation_id = id;
  {
    std::lock_guard<std::mutex> g(f.lock);
    if (!f.mode)
      return CITIZENSDK_ERROR_UNAVAILABLE;
    value.value = f.keys.count(fixture_key(key)) ? 1 : 0;
  }
  complete(context, &value);
  return 0;
}
int32_t fixture_any(void *raw, uint64_t id, uint32_t index, void *context,
                    citizensdk_host_bool_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  citizensdk_host_bool_result_v1_t value{};
  value.struct_size = sizeof(value);
  value.abi_version = CITIZENSDK_ABI_VERSION;
  value.host_operation_id = id;
  {
    std::lock_guard<std::mutex> g(f.lock);
    value.value =
        std::any_of(f.keys.begin(), f.keys.end(),
                    [index](const auto &key) { return key.first == index; })
            ? 1
            : 0;
  }
  complete(context, &value);
  return 0;
}
int32_t fixture_wrap(void *raw, uint64_t id,
                     citizensdk_host_wallet_key_ref_v1_t key,
                     citizensdk_host_id128_t, citizensdk_bytes_view_t plaintext,
                     void *context,
                     citizensdk_host_bytes_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  std::vector<uint8_t> token(8);
  {
    std::lock_guard<std::mutex> g(f.lock);
    if (!f.mode)
      return CITIZENSDK_ERROR_UNAVAILABLE;
    if (plaintext.len != 32 || !plaintext.data ||
        !f.keys.count(fixture_key(key)))
      return CITIZENSDK_ERROR_INVALID_ARGUMENT;
    const auto number = f.next_wrap++;
    for (size_t i = 0; i < 8; ++i)
      token[i] = static_cast<uint8_t>(number >> (8 * i));
    auto value = std::make_unique<FixtureDek>();
    value->key = fixture_key(key);
    std::copy_n(plaintext.data, 32, value->bytes.begin());
    f.wrapped.emplace(token, std::move(value));
  }
  citizensdk_host_bytes_result_v1_t value{};
  value.struct_size = sizeof(value);
  value.abi_version = CITIZENSDK_ABI_VERSION;
  value.host_operation_id = id;
  value.kind = CITIZENSDK_HOST_BYTES_WRAPPED_DEK;
  value.bytes = {token.data(), token.size()};
  complete(context, &value);
  return 0;
}
int32_t fixture_unwrap(void *raw, uint64_t id,
                       citizensdk_host_wallet_key_ref_v1_t key,
                       citizensdk_bytes_view_t wrapped,
                       citizensdk_mutable_bytes_view_t output, void *context,
                       citizensdk_host_status_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  {
    std::lock_guard<std::mutex> g(f.lock);
    if (!f.mode)
      return CITIZENSDK_ERROR_UNAVAILABLE;
    if (!wrapped.data || wrapped.len != 8 || !output.data || output.len != 32)
      return CITIZENSDK_ERROR_INVALID_ARGUMENT;
    const auto found =
        f.wrapped.find(std::vector<uint8_t>(wrapped.data, wrapped.data + 8));
    if (found == f.wrapped.end() || found->second->key != fixture_key(key))
      return CITIZENSDK_ERROR_KEY_INVALIDATED;
    std::copy_n(found->second->bytes.begin(), 32, output.data);
  }
  fixture_complete(id, 0, context, complete);
  return 0;
}
int32_t fixture_retire(void *raw, uint64_t id,
                       citizensdk_host_wallet_key_ref_v1_t key,
                       citizensdk_host_id128_t, void *context,
                       citizensdk_host_status_completion_v1_t complete) {
  auto &f = *static_cast<FfiFixture *>(raw);
  {
    std::lock_guard<std::mutex> g(f.lock);
    ++f.retire_calls;
    if (f.retire_error != 0) return f.retire_error;
    f.keys.erase(fixture_key(key));
    for (auto it = f.wrapped.begin(); it != f.wrapped.end();) {
      if (it->second->key == fixture_key(key))
        it = f.wrapped.erase(it);
      else
        ++it;
    }
  }
  fixture_complete(id, 0, context, complete);
  return 0;
}
} // namespace
// SDK公开预检认领独占空间；测试不复制链身份或数据库schema。
static std::string scope_info(uint64_t lease){
  uint64_t size=0;if(citizensdk_storage_info(lease,nullptr,0,&size))throw std::runtime_error("Storage info failed");
  std::string json(size,'\0');if(citizensdk_storage_info(lease,reinterpret_cast<uint8_t *>(json.data()),json.size(),&size))throw std::runtime_error("Storage info copy failed");
  sqlite3 *db{};sqlite3_stmt *p{};
  if(sqlite3_open(":memory:",&db)!=SQLITE_OK)throw std::runtime_error("JSON parser failed");
  const int prepare=sqlite3_prepare_v2(db,"SELECT json_extract(?1,'$.scope')",-1,&p,nullptr);
  std::string scope;
  if(prepare==SQLITE_OK){sqlite3_bind_text(p,1,json.data(),json.size(),SQLITE_TRANSIENT);if(sqlite3_step(p)==SQLITE_ROW&&sqlite3_column_type(p,0)==SQLITE_TEXT)scope=reinterpret_cast<const char *>(sqlite3_column_text(p,0));}
  sqlite3_finalize(p);sqlite3_close(db);if(scope.empty())throw std::runtime_error("SDK scope missing");return scope;
}
static thread_local std::string open_error;
extern "C" APP_TEST_EXPORT const char *app_sdk_error(){return open_error.c_str();}
extern "C" APP_TEST_EXPORT uint64_t app_sdk_open(uint32_t modules){
  open_error.clear();
  try {
    auto f=std::make_unique<FfiFixture>();
    f->directory=std::filesystem::path(environment("CITIZENAPP_TEST_WORK_DIR"))/("sdk-"+std::to_string(std::random_device{}()));
    std::filesystem::create_directory(f->directory);chmod(f->directory.c_str(),0700);
    std::string country="CN",network,scope,root=f->directory.string();
    citizensdk_create_options_t options{};options.struct_size=sizeof(options);options.abi_version=CITIZENSDK_ABI_VERSION;
    citizensdk_stores_v1_t stores{};stores.struct_size=sizeof(stores);stores.abi_version=CITIZENSDK_ABI_VERSION;
    if(modules&~CITIZENSDK_MODULE_QR){
      std::ifstream file(std::filesystem::path(environment("CITIZENSDK_ASSET_DIR"))/"citizenchain-cn.json",std::ios::binary);
      network.assign(std::istreambuf_iterator<char>(file),{});if(!file||network.empty())throw std::runtime_error("SDK country input missing");
      options.country_code={reinterpret_cast<const uint8_t *>(country.data()),country.size()};
      options.network_config={reinterpret_cast<const uint8_t *>(network.data()),network.size()};
      const auto claimed=citizensdk_storage_open(options.country_code,options.network_config,{reinterpret_cast<const uint8_t *>(root.data()),root.size()},1,modules,&f->lease);if(claimed)throw std::runtime_error("SDK storage lease code="+std::to_string(claimed));
      scope=scope_info(f->lease);stores.scope={reinterpret_cast<const uint8_t *>(scope.data()),scope.size()};
    }
    citizensdk_store_v1_t public_config{},secure_config{};
    if(modules&CITIZENSDK_MODULE_CHAIN){f->public_db=std::make_unique<SqliteStore>(f->directory/"public",false);f->public_sqlite={f.get(),f->public_db->config()};public_config=fixture_config(f->public_sqlite);stores.public_store=&public_config;}
    if(modules&(CITIZENSDK_MODULE_WALLET|CITIZENSDK_MODULE_SIGNING)){
      f->secure=std::make_unique<SqliteStore>(f->directory/"secure",true);f->secure_sqlite={f.get(),f->secure->config()};secure_config=fixture_config(f->secure_sqlite);stores.secure_store=&secure_config;
      f->vault={sizeof(f->vault),CITIZENSDK_ABI_VERSION,f.get(),fixture_availability,fixture_status,fixture_has,fixture_wrap,fixture_unwrap,fixture_retire,fixture_status,fixture_any};stores.secret_vault=&f->vault;
    }
    const auto created=citizensdk_create(&options,modules,&stores,&f->handle);if(created)throw std::runtime_error("SDK test create code="+std::to_string(created));
    if(citizensdk_set_event_callback(f->handle,fixture_event,f.get())){citizensdk_destroy(f->handle);throw std::runtime_error("SDK callback registration failed");}
    const auto handle=f->handle;std::lock_guard<std::mutex> guard(ffi_fixture_lock);ffi_fixtures.emplace(handle,std::move(f));return handle;
  }catch(const std::exception &error){open_error=error.what();return 0;}catch(...){open_error="Test host failure";return 0;}
}
extern "C" APP_TEST_EXPORT int32_t
app_sdk_close(uint64_t handle) {
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end())
    return 2;
  auto code = citizensdk_set_event_callback(handle, nullptr, nullptr);
  if (code)
    return code;
  code = citizensdk_destroy(handle);
  if (code)
    return code;
  const auto directory = found->second->directory;
  if(found->second->lease){const auto released=citizensdk_storage_close(found->second->lease);if(released)return released;found->second->lease=0;}
  ffi_fixtures.erase(found);
  std::filesystem::remove_all(directory);
  return 0;
}

// 模式只控制有限物理夹具：0不可用、1可用、2确保密钥失败、3确保密钥等待真实终态。 / The mode only controls limited physical fixtures: 0 unavailable, 1 available, 2 ensure that the key fails, 3 ensure that the key waits for the real end state.
extern "C" APP_TEST_EXPORT int32_t app_sdk_vault(uint64_t handle,
                                                                int32_t mode) {
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end() || mode < 0 || mode > 3)
    return 1;
  std::lock_guard<std::mutex> g(found->second->lock);
  found->second->mode = mode;
  return 0;
}
extern "C" APP_TEST_EXPORT int32_t
app_sdk_vault_pending(uint64_t handle) {
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end())
    return 0;
  std::lock_guard<std::mutex> g(found->second->lock);
  return found->second->pending ? 1 : 0;
}
extern "C" APP_TEST_EXPORT int32_t
app_sdk_vault_complete(uint64_t handle, int32_t code) {
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end())
    return 2;
  std::optional<FixtureStatus> pending;
  {
    auto &f = *found->second;
    std::lock_guard<std::mutex> g(f.lock);
    pending = std::move(f.pending);
    f.pending.reset();
    if (pending && code == 0)
      f.keys.insert(pending->key);
  }
  if (!pending)
    return 7;
  fixture_complete(pending->id, code, pending->context, pending->complete);
  return 0;
}

// 消费方只注入有限IO故障、等待点和物理调用计数，不替代SDK业务协议。 / The consumer only injects limited IO failures, waiting points and physical call counts, and does not replace the SDK business protocol.
extern "C" APP_TEST_EXPORT int32_t
app_sdk_store(uint64_t handle, int32_t failures, int32_t hold) {
  if (failures < -1 || (hold != 0 && hold != 1)) return 1;
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end()) return 2;
  auto &f = *found->second;
  {
    std::lock_guard<std::mutex> lock(f.lock);
    f.store_failures = failures;
    f.store_hold = hold != 0;
  }
  f.store_ready.notify_all();
  return 0;
}
extern "C" APP_TEST_EXPORT int32_t
app_sdk_store_pending(uint64_t handle) {
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end()) return 0;
  std::lock_guard<std::mutex> lock(found->second->lock);
  return static_cast<int32_t>(found->second->store_pending);
}
extern "C" APP_TEST_EXPORT int32_t
app_sdk_vault_failure(uint64_t handle, int32_t status, int32_t retire) {
  const auto allowed = [](int32_t code) {
    return code == 0 || code == CITIZENSDK_ERROR_CANCELLED ||
           code == CITIZENSDK_ERROR_AUTHENTICATION_CANCELLED ||
           code == CITIZENSDK_ERROR_STORAGE || code == CITIZENSDK_ERROR_UNAVAILABLE;
  };
  if (!allowed(status) || !allowed(retire)) return 1;
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end()) return 2;
  std::lock_guard<std::mutex> lock(found->second->lock);
  found->second->status_error = status;
  found->second->retire_error = retire;
  return 0;
}
extern "C" APP_TEST_EXPORT uint64_t
app_sdk_counter(uint64_t handle, uint32_t kind) {
  std::lock_guard<std::mutex> guard(ffi_fixture_lock);
  auto found = ffi_fixtures.find(handle);
  if (found == ffi_fixtures.end()) return 0;
  std::lock_guard<std::mutex> lock(found->second->lock);
  const auto &f = *found->second;
  switch (kind) {
  case 0: return f.store_calls;
  case 1: return f.status_calls;
  case 2: return f.retire_calls;
  default: return 0;
  }
}

// 直接执行真实Core公开ABI，验证BUSY拒绝不会消费准备资源；不构造业务结果。 / Directly execute the real Core public ABI to verify that BUSY refuses not to consume preparation resources; do not construct business results.

// 回调只复制公开整数事件，结果句柄仍由Dart测试消费者恰好释放一次。
extern "C" APP_TEST_EXPORT int32_t app_sdk_next_event(uint64_t handle,citizensdk_event_t *event){
  if(!event)return -1;std::lock_guard<std::mutex> guard(ffi_fixture_lock);auto f=ffi_fixtures.find(handle);if(f==ffi_fixtures.end())return -1;
  std::lock_guard<std::mutex> events(f->second->events_lock);if(f->second->events.empty())return 0;*event=f->second->events.front();f->second->events.pop_front();return 1;
}

extern "C" APP_TEST_EXPORT int32_t app_sdk_prepared_ownership() {
  struct Completion {
    std::mutex lock;
    std::condition_variable ready;
    std::map<uint64_t, uint64_t> results;
    uint64_t take(uint64_t request) {
      std::unique_lock<std::mutex> guard(lock);
      assert(ready.wait_for(guard, std::chrono::seconds(5), [&] { return results.count(request) != 0; }));
      const auto result = results.at(request);
      results.erase(request);
      return result;
    }
  } completed;
  const auto handle = app_sdk_open(CITIZENSDK_MODULE_WALLET);
  assert(handle != 0);
  assert(app_sdk_vault(handle, 3) == 0);
  assert(citizensdk_set_event_callback(handle, [](void *raw, const citizensdk_event_t *event) {
    if (event->event_type != CITIZENSDK_EVENT_REQUEST_COMPLETED) return;
    auto &value = *static_cast<Completion *>(raw);
    std::lock_guard<std::mutex> guard(value.lock);
    assert(value.results.emplace(event->request_id, event->result).second);
    value.ready.notify_all();
  }, &completed) == 0);
  citizensdk_request_id_t request{};
  assert(citizensdk_prepare_wallet_creation(handle, 12, {nullptr, 0}, &request) == 0);
  auto result = completed.take(request);
  citizensdk_prepared_wallet_info_t prepared{};
  prepared.struct_size = sizeof(prepared);
  prepared.abi_version = CITIZENSDK_ABI_VERSION;
  assert(citizensdk_result_get_prepared_wallet(result, &prepared) == 0);
  assert(citizensdk_result_release(result) == 0);
  assert(citizensdk_commit_wallet_creation(handle, prepared.prepared_wallet, &request) == 0);
  const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(5);
  while (!app_sdk_vault_pending(handle) && std::chrono::steady_clock::now() < until)
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  assert(app_sdk_vault_pending(handle) == 1);
  assert(citizensdk_prepared_wallet_release(handle, prepared.prepared_wallet) == CITIZENSDK_ERROR_BUSY);
  assert(citizensdk_prepared_wallet_release(handle, prepared.prepared_wallet) == CITIZENSDK_ERROR_BUSY);
  assert(app_sdk_vault_complete(handle, 0) == 0);
  result = completed.take(request);
  citizensdk_result_info_t info{};
  info.struct_size = sizeof(info);
  info.abi_version = CITIZENSDK_ABI_VERSION;
  assert(citizensdk_result_get_info(result, &info) == 0);
  assert(info.error_code == 0);
  assert(citizensdk_result_release(result) == 0);
  // 成功提交已消费准备资源；再次归还只允许幂等成功或明确的无效句柄。 / Successful submission has consumed the preparation resource; returning it again may only succeed idempotently or report an explicit invalid handle.
  const auto released = citizensdk_prepared_wallet_release(handle, prepared.prepared_wallet);
  assert(released == 0 || released == CITIZENSDK_ERROR_INVALID_HANDLE);
  assert(app_sdk_close(handle) == 0);
  return 0;
}

// 公开同步纯值入口：只展平C参数，CC58、SCALE和事件校验仍由同一Core执行。
// 输入仅在调用期间借用；输出沿Core的空缓冲查询合同，不含终止NUL。
extern "C" APP_TEST_EXPORT int32_t citizensdk_cc58_encode_flat(
    const uint8_t *country, uint64_t country_size,
    const uint8_t *config, uint64_t config_size,
    const uint8_t *account, uint8_t *output, uint64_t capacity,
    uint64_t *required) {
  return citizensdk_cc58_encode({country, country_size}, {config, config_size},
      reinterpret_cast<const citizensdk_account_id_t *>(account), output,
      capacity, required);
}

extern "C" APP_TEST_EXPORT int32_t citizensdk_cc58_decode_flat(
    const uint8_t *country, uint64_t country_size,
    const uint8_t *config, uint64_t config_size,
    const uint8_t *address, uint64_t address_size, uint8_t *account) {
  return citizensdk_cc58_decode({country, country_size}, {config, config_size},
      {address, address_size}, reinterpret_cast<citizensdk_account_id_t *>(account));
}

extern "C" APP_TEST_EXPORT int32_t citizensdk_chain_codec_flat(
    const uint8_t *metadata, uint64_t metadata_size,
    const uint8_t *request, uint64_t request_size,
    uint8_t *output, uint64_t capacity, uint64_t *required) {
  return citizensdk_chain_codec({metadata, metadata_size}, {request, request_size},
      output, capacity, required);
}

extern "C" APP_TEST_EXPORT int32_t citizensdk_decode_system_events_flat(
    const uint8_t *metadata, uint64_t metadata_size,
    const uint8_t *events, uint64_t events_size,
    uint8_t *output, uint64_t capacity, uint64_t *required) {
  return citizensdk_decode_system_events({metadata, metadata_size}, {events, events_size},
      output, capacity, required);
}
