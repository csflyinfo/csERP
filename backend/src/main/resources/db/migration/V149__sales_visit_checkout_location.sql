-- 管理通 APP：主动离店时的单次定位快照。
-- 与签到定位字段分离；不采集轨迹，不用离店请求时间伪造定位采集时间。
ALTER TABLE sales_visit_record ADD COLUMN leave_longitude DECIMAL(11,7);
ALTER TABLE sales_visit_record ADD COLUMN leave_latitude DECIMAL(10,7);
ALTER TABLE sales_visit_record ADD COLUMN leave_accuracy DECIMAL(10,2);
ALTER TABLE sales_visit_record ADD COLUMN leave_reference_time VARCHAR(40);
