-- 管理通 APP 隔离联调夹具（仅限全新的 H2 测试库，禁止在 backend/data/erp-v1 执行）。
-- 账号沿用隔离库内置 admin/admin123，仅在此库绑定专用业务员与测试仓。
-- 每次验收使用新的空库；本脚本刻意不做任何按单号前缀删除或真实单据清理。

INSERT INTO base_employee(employee_id,employee_code,employee_name,mobile,department,position,status)
VALUES('E2E_EMP_1','E2ES001','联调业务员','13900000001','销售部','业务员','NORMAL');

INSERT INTO base_warehouse(warehouse_id,warehouse_code,warehouse_name,status)
VALUES('E2E_WH_1','E2EWH1','联调一号仓','NORMAL'),
      ('E2E_WH_2','E2EWH2','联调二号仓','NORMAL');

UPDATE sys_user_runtime SET employee_id='E2E_EMP_1' WHERE user_id='U0001' AND username='admin';
INSERT INTO sys_user_warehouse(id,user_id,warehouse_id,is_primary)
VALUES('E2E_UW_1','U0001','E2E_WH_1',TRUE),
      ('E2E_UW_2','U0001','E2E_WH_2',FALSE);

UPDATE base_price_group SET enabled=TRUE WHERE price_group_code='PG01';
INSERT INTO base_customer(customer_id,customer_code,customer_name,contact_name,mobile,salesman,salesman_code,
                          status,price_group_code,longitude,latitude)
VALUES('E2E_CUST_1','E2EC001','联调客户一','店主一','13900000101','联调业务员','E2ES001',
       'NORMAL','PG01',121.4741000,31.2305000),
      ('E2E_CUST_2','E2EC002','联调客户二','店主二','13900000102','联调业务员','E2ES001',
       'NORMAL','PG01',121.4751000,31.2315000);

INSERT INTO base_customer_address(address_id,customer_code,address_name,contact_name,contact_mobile,
                                  province,city,district,detail_address,longitude,latitude,is_default,sort_order,status)
VALUES('E2E_ADDR_1','E2EC001','门店地址','店主一','13900000101','上海市','上海市','黄浦区',
       '联调路 1 号',121.4741000,31.2305000,1,1,'NORMAL');

INSERT INTO base_category(category_id,category_code,category_name,parent_id,parent_code,status)
VALUES('E2E_CAT_1','E2ECAT1','联调饮料',NULL,NULL,'NORMAL'),
      ('E2E_CAT_2','E2ECAT2','联调包装水','E2E_CAT_1','E2ECAT1','NORMAL');

INSERT INTO base_goods(goods_id,goods_code,goods_name,base_unit,standard_price,min_sale_price,
                       category_name,brand_name,can_sale,status,unit_config,tax_rate)
VALUES('E2E_GOODS_1','E2EG001','联调饮用水','瓶',2,1.5,'联调包装水','联调品牌',TRUE,'NORMAL',
       '[{"unitName":"瓶","convertQty":1,"standardPrice":2,"barcode":"E2EB001","enabled":true,"isSaleUnit":true},'
       || '{"unitName":"箱","convertQty":24,"standardPrice":36,"barcode":"E2EB024","enabled":true,"isSaleUnit":true}]',
       '13%');

INSERT INTO base_price_group_item(id,goods_code,price_group_code,unit_level,price,is_active)
VALUES('E2E_PGI_1','E2EG001','PG01',2,34,TRUE);

INSERT INTO inv_stock_balance(balance_id,goods_code,goods_name,warehouse,physical_qty,locked_qty,frozen_qty,
                              available_qty,purchase_on_way,cost_price,stock_amount,last_inout_time)
VALUES('E2E_STOCK_1','E2EG001','联调饮用水','联调一号仓',1000,0,0,1000,0,1.2,1200,CURRENT_TIMESTAMP),
      ('E2E_STOCK_2','E2EG001','联调饮用水','联调二号仓',50,0,0,50,0,1.2,60,CURRENT_TIMESTAMP);

INSERT INTO inv_batch_stock(batch_stock_id,goods_code,goods_name,warehouse,batch_no,production_date,expiry_date,
                            qty,locked_qty,cost_price,stock_amount,status,last_inout_time)
VALUES('E2E_BATCH_1','E2EG001','联调饮用水','联调一号仓','E2EBATCH001',CURRENT_DATE,DATEADD('DAY',365,CURRENT_DATE),
       1000,0,1.2,1200,'NORMAL',CURRENT_TIMESTAMP),
      ('E2E_BATCH_2','E2EG001','联调饮用水','联调二号仓','E2EBATCH002',CURRENT_DATE,DATEADD('DAY',365,CURRENT_DATE),
       50,0,1.2,60,'NORMAL',CURRENT_TIMESTAMP);

UPDATE base_fund_account SET sales_app_enabled=TRUE,sales_app_payment_method='CASH',
       sales_app_sort_order=1,sales_app_proof_required=FALSE WHERE fund_account_id='FA_SYS_01';
UPDATE base_fund_account SET sales_app_enabled=TRUE,sales_app_payment_method='WECHAT',
       sales_app_sort_order=2,sales_app_proof_required=FALSE WHERE fund_account_id='FA_SYS_03';
INSERT INTO sales_app_employee_fund_account(binding_id,employee_id,fund_account_id,status)
VALUES('E2E_FUND_BIND_1','E2E_EMP_1','FA_SYS_01','NORMAL'),
      ('E2E_FUND_BIND_2','E2E_EMP_1','FA_SYS_03','NORMAL');
